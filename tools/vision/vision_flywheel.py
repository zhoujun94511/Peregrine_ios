#!/usr/bin/env python3
"""Automated Vision Dataset Mining, Incremental Training & Convergence Flywheel.

Invoked after real-device Peregrine test runs (or by the `peregrine-vision-flywheel` skill):
  1. Scans completed runs in `tools/launch/.local/rounds/run-*/` not yet ingested.
  2. Mines high-value frames (sparse-AX, OCR/blind-grid/ad/recovery frames + diverse samples),
     filters out blank/corrupt frames, and globally deduplicates via SHA-256 + Pillow dHash.
  3. Persists state & metric history in `tools/vision/.local/flywheel_state.json`.
  4. Evaluates convergence criteria and automatically halts retraining once target accuracy
     is reached or plateaued (unless explicitly re-armed with `--rearm`).
  5. Promotes a new `PGVisualIconDetector.mlmodelc` ONLY on monotonic metric improvement
     within the <= 6 MB bundle budget.
"""

from __future__ import annotations

import argparse
import glob
import hashlib
import io
import json
import os
import subprocess
import sys
import zipfile
from datetime import datetime, timezone
from pathlib import Path

from model_install import atomic_replace_dir, load_production_metrics, promotion_allowed, save_production_metrics
from extract_shots_dataset import CANONICAL_CLASSES, HAS_PIL, compute_dhash, hamming_distance, open_shots
from taxonomy import get_classes

DEFAULT_STATE_PATH = Path("tools/vision/.local/flywheel_state.json")
DEFAULT_DATASET_DIR = Path("tools/vision/.local/dataset")
DEFAULT_EXPORT_DIR = Path("tools/vision/.local/export")
DEFAULT_ROUNDS_GLOB = "tools/launch/.local/rounds/run-*"

# Convergence thresholds (auto-stop retraining once reached on val >= MIN_VAL_FOR_CONVERGENCE)
CONVERGENCE_MIN_VAL_IMAGES = 80
CONVERGENCE_CLOSE_PRECISION = 0.93
CONVERGENCE_CLOSE_RECALL = 0.88
CONVERGENCE_AD_BADGE_PRECISION = 0.90
CONVERGENCE_AD_BADGE_RECALL = 0.85
CONVERGENCE_MACRO_PRECISION = 0.88
CONVERGENCE_MACRO_RECALL = 0.85
PLATEAU_MIN_DELTA_F1 = 0.005
PLATEAU_STREAK_LIMIT = 2
MAX_MODEL_MB = 6.5


def utc_now() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def load_state(path: Path) -> dict:
    if path.exists():
        try:
            return json.loads(path.read_text(encoding="utf-8"))
        except (OSError, UnicodeError, json.JSONDecodeError, TypeError, ValueError) as exc:
            # Never silently discard accumulated history: keep the corrupt file for recovery.
            backup = path.with_suffix(path.suffix + f".corrupt-{int(datetime.now().timestamp())}")
            try:
                path.replace(backup)
            except OSError:
                pass
            print(f"WARNING: corrupt flywheel state ({exc}); moved to {backup}", file=sys.stderr)
    return {
        "status": "active",  # active | converged
        "converged_reason": "",
        "ingested_runs": [],
        "seen_sha256": [],
        "seen_dhashes": [],
        "pending_new_images": 0,
        "best_macro_f1": 0.0,
        "best_close_f1": 0.0,
        "plateau_streak": 0,
        "best_model_path": "",
        "history": [],
    }


def save_state(path: Path, state: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(path.suffix + ".tmp")
    tmp.write_text(json.dumps(state, indent=2, ensure_ascii=False), encoding="utf-8")
    os.replace(tmp, path)


def is_quality_frame(raw_bytes: bytes) -> bool:
    """Reject tiny/corrupt or near-solid blank (all-black/all-white) screenshots."""
    if len(raw_bytes) < 4096:
        return False
    if not HAS_PIL:
        return True
    try:
        from PIL import Image, ImageStat  # type: ignore

        with Image.open(io.BytesIO(raw_bytes)) as img:
            w, h = img.size
            if w < 180 or h < 300:
                return False
            gray = img.convert("L").resize((64, 64))
            stat = ImageStat.Stat(gray)
            stddev = stat.stddev[0] if stat.stddev else 0.0
            # Reject flat monochrome / blank splash screens
            return stddev >= 10.0
    except (OSError, ValueError, TypeError, AttributeError, ImportError):
        return False


def priority_step_indices_from_events(events_path: Path) -> set[int]:
    """Identify step numbers corresponding to hard/high-value scenes from peregrine-events.jsonl."""
    priority_steps: set[int] = set()
    if not events_path.exists():
        return priority_steps
    action_idx = 0
    try:
        with events_path.open("r", encoding="utf-8") as f:
            for line in f:
                line = line.strip()
                if not line:
                    continue
                ev = json.loads(line)
                et = ev.get("event_type", "")
                if et == "action_start":
                    action_idx += 1
                if et in ("observation_ocr", "observation_visual_detector", "hang_detected", "ocr_error_surface"):
                    priority_steps.add(max(1, action_idx))
                    priority_steps.add(action_idx + 1)
                elif et == "recovery_observation" and ev.get("scene") in ("ad", "paywall", "outside"):
                    priority_steps.add(max(1, action_idx))
                elif et == "exploration_planning" and ev.get("stage") in ("external_exit_blocked", "external_exit_observed"):
                    priority_steps.add(max(1, action_idx))
    except (OSError, UnicodeError, json.JSONDecodeError, TypeError, ValueError, AttributeError, KeyError):
        pass
    return priority_steps


def parse_step_num(member_name: str) -> int:
    stem = Path(member_name).stem
    prefix = stem.split("-", 1)[0]
    try:
        return int(prefix)
    except ValueError:
        return 0


def ingest_new_runs(
    state: dict,
    rounds_glob: str,
    dataset_dir: Path,
    max_per_run: int,
    dhash_threshold: int,
    val_ratio: float,
    dry_run: bool,
    allow_annotated: bool = False,
    taxonomy: str = "v1",
) -> dict:
    active_classes = get_classes(taxonomy)
    app_splits = state.setdefault("app_splits", {})
    splits_file = dataset_dir / "app_splits.json"
    if splits_file.exists():
        try:
            for k, v in json.loads(splits_file.read_text(encoding="utf-8")).items():
                app_splits.setdefault(str(k), str(v))
        except (OSError, UnicodeError, json.JSONDecodeError, TypeError, ValueError, AttributeError):
            pass
    elif (dataset_dir / "manifest.json").exists():
        try:
            man = json.loads((dataset_dir / "manifest.json").read_text(encoding="utf-8"))
            for item in man.get("items") or []:
                g, sp = item.get("group"), item.get("split")
                if g and sp in ("train", "val"):
                    app_splits.setdefault(str(g), str(sp))
        except (OSError, UnicodeError, json.JSONDecodeError, TypeError, ValueError, AttributeError, KeyError):
            pass
    ingested = set(state.get("ingested_runs", []))
    seen_order: list[str] = list(state.get("seen_sha256", []))
    seen_sha = set(seen_order)
    seen_dh: list[int] = list(state.get("seen_dhashes", []))

    round_dirs = sorted(Path(p) for p in glob.glob(rounds_glob) if Path(p).is_dir())
    new_runs = []
    added_total = 0
    hard_frames_added = 0
    rejected_quality = 0
    rejected_dup = 0
    skipped_annotated_runs: list[str] = []
    if not dry_run:
        for split in ("train", "val"):
            (dataset_dir / "images" / split).mkdir(parents=True, exist_ok=True)
            (dataset_dir / "labels" / split).mkdir(parents=True, exist_ok=True)

    existing_train = len(list((dataset_dir / "images" / "train").glob("*.*"))) if (dataset_dir / "images" / "train").exists() else 0
    existing_val = len(list((dataset_dir / "images" / "val").glob("*.*"))) if (dataset_dir / "images" / "val").exists() else 0

    for rdir in round_dirs:
        run_id = rdir.name
        if run_id in ingested:
            continue
        shots_zip = rdir / "device" / "peregrine-shots.zip"
        if not shots_zip.exists():
            # Watchdog-aborted runs never zip, but the pulled folder still holds raw frames.
            shots_dir = rdir / "device" / "peregrine-shots"
            if not shots_dir.is_dir():
                continue
            shots_zip = shots_dir
        events_jsonl = rdir / "device" / "peregrine-events.jsonl"
        priority_steps = priority_step_indices_from_events(events_jsonl)

        # Unseen-App Holdout: keep every run of the same app bundle_id in the same split
        bundle_id = None
        if events_jsonl.exists():
            try:
                with events_jsonl.open("r", encoding="utf-8", errors="ignore") as ef:
                    for _ in range(10):
                        line = ef.readline()
                        if not line:
                            break
                        row = json.loads(line)
                        if row.get("event_type") == "task_start" and row.get("result"):
                            bundle_id = str(row["result"])
                            break
            except (OSError, UnicodeError, json.JSONDecodeError, TypeError, ValueError, AttributeError, KeyError):
                bundle_id = None
        with open_shots(shots_zip) as zf:
            all_imgs = sorted(
                n for n in zf.namelist()
                if not n.endswith("/") and n.lower().endswith((".jpg", ".jpeg", ".png"))
            )
            raw_imgs = [n for n in all_imgs if "/raw/" in f"/{n.lstrip('./')}"]
            if not raw_imgs and not allow_annotated:
                # Frames with baked-in debug boxes / caption bar would cause shortcut learning.
                skipped_annotated_runs.append(run_id)
                continue
            members = raw_imgs if raw_imgs else all_imgs
            if bundle_id and bundle_id in app_splits:
                run_split = app_splits[bundle_id]
            else:
                run_split = "val" if existing_val < int(round((existing_train + existing_val) * val_ratio)) else "train"
                if bundle_id and not dry_run:
                    app_splits[bundle_id] = run_split
            # Order hard/priority frames first, then evenly strided general frames
            pri = [m for m in members if parse_step_num(m) in priority_steps]
            rest = [m for m in members if parse_step_num(m) not in priority_steps]
            ordered = pri + rest

            kept_run = 0
            for name in ordered:
                if max_per_run > 0 and kept_run >= max_per_run:
                    break
                data = zf.read(name)
                if not is_quality_frame(data):
                    rejected_quality += 1
                    continue
                digest = hashlib.sha256(data).hexdigest()
                if digest in seen_sha:
                    rejected_dup += 1
                    continue
                dh = compute_dhash(data)
                if dh is not None:
                    if any(hamming_distance(dh, prev) <= dhash_threshold for prev in seen_dh):
                        rejected_dup += 1
                        continue
                    seen_dh.append(dh)
                seen_sha.add(digest)
                seen_order.append(digest)
                is_hard = parse_step_num(name) in priority_steps
                if is_hard:
                    hard_frames_added += 1

                split = run_split
                if split == "val":
                    existing_val += 1
                else:
                    existing_train += 1

                if not dry_run:
                    stem = Path(name).stem
                    ext = Path(name).suffix.lower() or ".jpg"
                    out_img = dataset_dir / "images" / split / f"{run_id}__{stem}{ext}"
                    out_lbl = dataset_dir / "labels" / split / f"{run_id}__{stem}.txt"
                    out_img.write_bytes(data)
                    if not out_lbl.exists():
                        out_lbl.write_text("", encoding="utf-8")

                kept_run += 1
                added_total += 1

        new_runs.append(run_id)
        if not dry_run:
            ingested.add(run_id)

    if not dry_run:
        (dataset_dir / "classes.txt").write_text("\n".join(active_classes) + "\n", encoding="utf-8")
        yaml_lines = [
            f"path: {dataset_dir.resolve()}",
            "train: images/train",
            "val: images/val",
            f"nc: {len(active_classes)}",
            "names:",
        ] + [f"  {i}: {name}" for i, name in enumerate(active_classes)]
        (dataset_dir / "dataset.yaml").write_text("\n".join(yaml_lines) + "\n", encoding="utf-8")
        splits_file.write_text(json.dumps(app_splits, indent=2, sort_keys=True), encoding="utf-8")

        state["ingested_runs"] = sorted(ingested)
        state["seen_sha256"] = seen_order[-50000:]
        state["seen_dhashes"] = seen_dh[-50000:]
        state["pending_new_images"] = int(state.get("pending_new_images", 0)) + added_total

    return {
        "new_runs": new_runs,
        "added_images": added_total,
        "hard_frames_added": hard_frames_added,
        "rejected_quality": rejected_quality,
        "rejected_dup": rejected_dup,
        "skipped_annotated_runs": skipped_annotated_runs,
        "dataset_train": existing_train,
        "dataset_val": existing_val,
        "dry_run": dry_run,
    }


def count_labeled(dataset_dir: Path, split: str) -> int:
    seen: set[str] = set()
    for folder in ("labels_gold", "labels"):
        lbl_dir = dataset_dir / folder / split
        if not lbl_dir.exists():
            continue
        for p in lbl_dir.glob("*.txt"):
            if p.read_text(encoding="utf-8").strip():
                seen.add(p.stem)
    return len(seen)


def has_debug_caption_footer(raw_bytes: bytes) -> bool:
    """Detect Peregrine's dark bottom debug footer bar (`#123 CLICK snapshot...`)."""
    if not HAS_PIL:
        return False
    try:
        from PIL import Image, ImageStat  # type: ignore

        with Image.open(io.BytesIO(raw_bytes)) as im:
            w, h = im.size
            if h < 100 or w < 100:
                return False
            footer = im.crop((0, h - 14, w, h)).convert("L")
            mean_val = ImageStat.Stat(footer).mean[0]
            return 25.0 <= mean_val <= 95.0
    except (OSError, ValueError, TypeError, AttributeError, ImportError):
        return False


def compute_f1(p: float, r: float) -> float:
    return (2.0 * p * r / (p + r)) if (p + r) > 0.0 else 0.0


def evaluate_convergence(eval_summary: dict, val_labeled: int, state: dict) -> dict:
    per_class = eval_summary.get("per_class", {})
    close = per_class.get("close_icon", {})
    ad_badge = per_class.get("ad_badge", {})
    close_p, close_r = float(close.get("precision", 0.0)), float(close.get("recall", 0.0))
    ad_p, ad_r = float(ad_badge.get("precision", 0.0)), float(ad_badge.get("recall", 0.0))

    gt_classes = [v for v in per_class.values() if (v.get("tp", 0) + v.get("fn", 0)) > 0]
    active_classes = gt_classes or [v for v in per_class.values() if (v.get("tp", 0) + v.get("fn", 0) + v.get("fp", 0)) > 0]
    macro_p = sum(float(v.get("precision", 0.0)) for v in active_classes) / max(1, len(active_classes))
    macro_r = sum(float(v.get("recall", 0.0)) for v in active_classes) / max(1, len(active_classes))
    macro_f1 = sum(
        compute_f1(float(v.get("precision", 0.0)), float(v.get("recall", 0.0)))
        for v in active_classes
    ) / max(1, len(active_classes))
    close_f1 = compute_f1(close_p, close_r)

    min_gate = bool(eval_summary.get("close_icon_gate", {}).get("passed", False))
    prev_best = float(state.get("best_macro_f1", 0.0))
    delta_f1 = macro_f1 - prev_best
    improved = macro_f1 > prev_best + 1e-6 and close_f1 >= float(state.get("best_close_f1", 0.0)) - 0.01

    target_met = (
        val_labeled >= CONVERGENCE_MIN_VAL_IMAGES
        and close_p >= CONVERGENCE_CLOSE_PRECISION
        and close_r >= CONVERGENCE_CLOSE_RECALL
        and ad_p >= CONVERGENCE_AD_BADGE_PRECISION
        and ad_r >= CONVERGENCE_AD_BADGE_RECALL
        and macro_p >= CONVERGENCE_MACRO_PRECISION
        and macro_r >= CONVERGENCE_MACRO_RECALL
    )

    plateau_streak = int(state.get("plateau_streak", 0))
    if min_gate and val_labeled >= CONVERGENCE_MIN_VAL_IMAGES and delta_f1 < PLATEAU_MIN_DELTA_F1:
        plateau_streak += 1
    else:
        plateau_streak = 0
    plateau_reached = plateau_streak >= PLATEAU_STREAK_LIMIT

    converged = target_met or plateau_reached
    reason = ""
    if target_met:
        reason = (
            f"target_accuracy_reached (val={val_labeled}, close_P={close_p:.3f}, close_R={close_r:.3f}, "
            f"ad_P={ad_p:.3f}, ad_R={ad_r:.3f}, macro_P={macro_p:.3f}, macro_R={macro_r:.3f})"
        )
    elif plateau_reached:
        reason = f"diminishing_returns_plateau ({plateau_streak} rounds delta_F1 < {PLATEAU_MIN_DELTA_F1})"

    return {
        "macro_precision": round(macro_p, 4),
        "macro_recall": round(macro_r, 4),
        "macro_f1": round(macro_f1, 4),
        "close_f1": round(close_f1, 4),
        "delta_f1": round(delta_f1, 4),
        "improved": improved,
        "min_gate_passed": min_gate,
        "plateau_streak": plateau_streak,
        "converged": converged,
        "converged_reason": reason,
    }


def should_halt_from_ledger(
    ledger_path: Path,
    *,
    min_gain: float = PLATEAU_MIN_DELTA_F1,
    max_stagnant: int = PLATEAU_STREAK_LIMIT,
) -> tuple[bool, str]:
    """Check experiments.jsonl for consecutive stagnant runs failing to beat best macro_f1."""
    path = Path(ledger_path)
    if not path.is_file():
        return False, ""
    scores: list[float] = []
    for raw in path.read_text(encoding="utf-8", errors="ignore").splitlines():
        if not raw.strip():
            continue
        try:
            rec = json.loads(raw)
        except (json.JSONDecodeError, TypeError, ValueError, AttributeError):
            continue
        val = rec.get("macro_f1")
        if isinstance(val, (int, float)):
            scores.append(float(val))
    if len(scores) < max_stagnant + 1:
        return False, ""
    best_so_far = scores[0]
    stagnant = 0
    for sc in scores[1:]:
        if sc >= best_so_far + min_gain:
            best_so_far = sc
            stagnant = 0
        else:
            stagnant += 1
    if stagnant >= max_stagnant:
        return True, f"ledger_convergence_plateau ({stagnant} runs < best {best_so_far:.4f} + {min_gain})"
    return False, ""


def dir_size_mb(path: Path) -> float:
    if not path.exists():
        return 0.0
    total = sum(p.stat().st_size for p in path.rglob("*") if p.is_file())
    return total / (1024.0 * 1024.0)


def main() -> int:
    parser = argparse.ArgumentParser(description="Peregrine Vision Flywheel orchestrator.")
    parser.add_argument("--state", type=Path, default=DEFAULT_STATE_PATH)
    parser.add_argument("--dataset", type=Path, default=DEFAULT_DATASET_DIR)
    parser.add_argument("--export-dir", type=Path, default=DEFAULT_EXPORT_DIR)
    parser.add_argument("--rounds-glob", default=DEFAULT_ROUNDS_GLOB)
    parser.add_argument("--max-per-run", type=int, default=40)
    parser.add_argument("--dhash-threshold", type=int, default=6)
    parser.add_argument("--val-ratio", type=float, default=0.15)
    parser.add_argument("--min-new-images", type=int, default=30, help="Min newly labeled images before triggering retrain")
    parser.add_argument("--epochs", type=int, default=40)
    parser.add_argument("--backend", choices=("torchvision",), default="torchvision")
    parser.add_argument("--taxonomy", choices=("v1", "v2"), default="v1", help="Class taxonomy (v1=7, v2=15 unified)")
    parser.add_argument("--unified", action="store_true", help="Train single unified RetinaNet model via train_unified_detector.py")
    parser.add_argument("--backbone", choices=("mobilenet_v3_large", "efficientnet_b0", "efficientnet_v2_s"), default="efficientnet_b0")
    parser.add_argument("--img-w", type=int, default=384)
    parser.add_argument("--img-h", type=int, default=640)
    parser.add_argument("--init-weights", type=Path, default=None, help="Optional warm-start .pt weights for unified fine-tuning")
    parser.add_argument("--copypaste-prob", type=float, default=0.35)
    parser.add_argument("--nms-conf", type=float, default=0.22)
    parser.add_argument("--auto-prelabel", action="store_true", help="Run prelabel_dataset.py (RF-DETR + Apple Vision OCR) automatically after ingest")
    parser.add_argument("--quantize", choices=("auto", "fp16", "int8"), default="auto")
    parser.add_argument("--check", action="store_true", help="Print current flywheel & convergence status only")
    parser.add_argument("--ingest-only", action="store_true", help="Only mine/deduplicate new screenshots without training")
    parser.add_argument("--train", action="store_true", help="Run Stage-1 localizer training + convergence evaluation if ready")
    parser.add_argument("--train-classifier", action="store_true", help="Run Stage-2 64x64 MobileNetV3-Small crop classifier training on gold val")
    parser.add_argument("--force", action="store_true", help="Bypass min-new-images threshold")
    parser.add_argument("--rearm", action="store_true", help="Reset converged status back to active")
    parser.add_argument("--dry-run", action="store_true", help="Preview ingestion without writing files")
    parser.add_argument("--allow-annotated", action="store_true", help="Also ingest archives without raw/ frames (debug boxes baked in; not recommended)")
    args = parser.parse_args()

    state = load_state(args.state)
    if args.rearm:
        state["status"] = "active"
        state["converged_reason"] = ""
        state["plateau_streak"] = 0
        if not args.dry_run:
            save_state(args.state, state)

    train_labeled = count_labeled(args.dataset, "train")
    val_labeled = count_labeled(args.dataset, "val")

    if args.check:
        report = {
            "status": state["status"],
            "converged_reason": state.get("converged_reason", ""),
            "ingested_runs_count": len(state.get("ingested_runs", [])),
            "pending_new_images": state.get("pending_new_images", 0),
            "labeled_train": train_labeled,
            "labeled_val": val_labeled,
            "best_macro_f1": state.get("best_macro_f1", 0.0),
            "best_close_f1": state.get("best_close_f1", 0.0),
            "best_model_path": state.get("best_model_path", ""),
            "rounds_trained": len(state.get("history", [])),
        }
        print(json.dumps(report, indent=2, ensure_ascii=False))
        return 0

    if state["status"] == "converged" and not args.force:
        print(json.dumps({
            "action": "skipped_converged",
            "status": "converged",
            "reason": state.get("converged_reason", ""),
            "best_macro_f1": state.get("best_macro_f1", 0.0),
            "hint": "Pass --rearm to resume automatic training on new app domains.",
        }, indent=2, ensure_ascii=False))
        return 0

    ingest_res = ingest_new_runs(
        state=state,
        rounds_glob=args.rounds_glob,
        dataset_dir=args.dataset,
        max_per_run=args.max_per_run,
        dhash_threshold=args.dhash_threshold,
        val_ratio=args.val_ratio,
        dry_run=args.dry_run,
        allow_annotated=args.allow_annotated,
        taxonomy=args.taxonomy,
    )
    if args.auto_prelabel and not args.dry_run and ingest_res.get("added_images", 0) > 0:
        pre_cmd = [
            sys.executable,
            str(Path(__file__).resolve().parent / "prelabel_dataset.py"),
            "--dataset", str(args.dataset),
            "--taxonomy", args.taxonomy,
            "--teacher", "rfdetr",
            "--ocr-upgrade",
        ]
        pre_proc = subprocess.run(pre_cmd, capture_output=True, text=True)
        ingest_res["auto_prelabel_rc"] = pre_proc.returncode
        if pre_proc.returncode == 0:
            try:
                import clean_dataset_noise as cdn
                ingest_res["auto_clean"] = cdn.clean_train_labels(args.dataset, backup=True)
            except (OSError, ImportError, TypeError, ValueError, KeyError, AttributeError) as exc:
                ingest_res["auto_clean_error"] = str(exc)

    if not args.dry_run:
        save_state(args.state, state)

    output = {"ingest": ingest_res, "status": state["status"]}
    if args.ingest_only or (not args.train and not args.train_classifier) or args.dry_run:
        output["labeled_train"] = count_labeled(args.dataset, "train")
        output["labeled_val"] = count_labeled(args.dataset, "val")
        print(json.dumps(output, indent=2, ensure_ascii=False))
        return 0

    if args.train_classifier:
        cls_dir = args.export_dir / "candidate_classifier"
        cls_cmd = [
            sys.executable,
            str(Path(__file__).resolve().parent / "train_icon_classifier.py"),
            "--dataset", str(args.dataset),
            "--export-dir", str(cls_dir),
            "--quantize", args.quantize,
        ]
        cls_proc = subprocess.run(cls_cmd, capture_output=True, text=True)
        cls_eval_path = cls_dir / "eval_summary.json"
        if cls_proc.returncode != 0 or not cls_eval_path.exists():
            output["train_classifier"] = {"failed": True, "returncode": cls_proc.returncode, "stderr": cls_proc.stderr[-1500:]}
        else:
            cls_eval = json.loads(cls_eval_path.read_text(encoding="utf-8"))
            chosen_var = cls_eval.get("chosen", "int8")
            var_stats = (cls_eval.get("variants") or {}).get(chosen_var, {})
            acc = float(var_stats.get("overall_accuracy", 0.0))
            close_stats = (var_stats.get("per_class") or {}).get("close_icon", {})
            close_ok = float(close_stats.get("precision", 0.0)) >= 0.90 and float(close_stats.get("recall", 0.0)) >= 0.80
            cls_promoted = False
            src_cls = cls_dir / chosen_var / "PGVisualIconClassifier.mlmodelc"
            if close_ok and src_cls.exists() and acc >= float(state.get("best_classifier_accuracy", 0.0)):
                dst_cls = args.export_dir / "PGVisualIconClassifier.mlmodelc"
                atomic_replace_dir(src_cls, dst_cls)
                state["best_classifier_accuracy"] = acc
                state["best_classifier_path"] = str(dst_cls)
                cls_promoted = True
            output["train_classifier"] = {
                "promoted": cls_promoted,
                "chosen": chosen_var,
                "overall_accuracy": acc,
                "close_icon": close_stats,
                "best_classifier_path": state.get("best_classifier_path", ""),
            }
        if not args.train:
            save_state(args.state, state)
            output["status"] = state["status"]
            print(json.dumps(output, indent=2, ensure_ascii=False))
            return 0

    train_labeled = count_labeled(args.dataset, "train")
    val_labeled = count_labeled(args.dataset, "val")
    if train_labeled < 20 or val_labeled < 5:
        output["train"] = {
            "skipped": True,
            "reason": f"insufficient_labeled_data (train={train_labeled}, val={val_labeled}; need >=20 train and >=5 val)",
        }
        print(json.dumps(output, indent=2, ensure_ascii=False))
        return 0

    if not args.force and state.get("pending_new_images", 0) < args.min_new_images and len(state.get("history", [])) > 0:
        output["train"] = {
            "skipped": True,
            "reason": f"below_min_new_images ({state.get('pending_new_images', 0)} < {args.min_new_images})",
        }
        print(json.dumps(output, indent=2, ensure_ascii=False))
        return 0

    if not args.force:
        halted, halt_reason = should_halt_from_ledger(args.export_dir / "experiments.jsonl")
        if halted:
            output["train"] = {"skipped": True, "reason": halt_reason}
            output["status"] = "converged_halted"
            print(json.dumps(output, indent=2, ensure_ascii=False))
            return 0

    cand_dir = args.export_dir / "candidate"
    stale_eval = cand_dir / "eval_summary.json"
    if stale_eval.exists():
        stale_eval.unlink()  # never let a previous round's metrics masquerade as this round's result
    if args.unified:
        cmd = [
            sys.executable,
            str(Path(__file__).resolve().parent / "train_unified_detector.py"),
            "--taxonomy", args.taxonomy,
            "--backbone", args.backbone,
            "--img-w", str(args.img_w),
            "--img-h", str(args.img_h),
            "--dataset", str(args.dataset),
            "--quantize", args.quantize,
            "--epochs", str(args.epochs),
            "--copypaste-prob", str(args.copypaste_prob),
            "--nms-conf", str(args.nms_conf),
            "--export-dir", str(cand_dir),
        ]
        if args.init_weights is not None:
            cmd += ["--init-weights", str(args.init_weights)]
    else:
        cmd = [
            sys.executable,
            str(Path(__file__).resolve().parent / "train_icon_detector.py"),
            "--backend", args.backend,
            "--taxonomy", args.taxonomy,
            "--quantize", args.quantize,
            "--data", str(args.dataset / "dataset.yaml"),
            "--epochs", str(args.epochs),
            "--export-dir", str(cand_dir),
        ]
    proc = subprocess.run(cmd, capture_output=True, text=True)
    eval_path = cand_dir / "eval_summary.json"
    if not eval_path.exists() or proc.returncode not in (0, 3):
        output["train"] = {"failed": True, "returncode": proc.returncode, "stderr": proc.stderr[-2000:]}
        print(json.dumps(output, indent=2, ensure_ascii=False))
        return 1

    eval_summary = json.loads(eval_path.read_text(encoding="utf-8"))
    if args.unified:
        chosen_var = eval_summary.get("chosen", "int8")
        var_metrics = eval_summary.get("variants", {}).get(chosen_var, {})
        eval_summary["per_class"] = var_metrics.get("per_class", {})
        eval_summary["close_icon_gate"] = {"passed": bool(eval_summary.get("gate4", {}).get("passed", False))}
        eval_summary["quantize_mode"] = chosen_var
        cand_model = cand_dir / chosen_var / "PGVisualIconDetector.mlmodelc"
        size_limit = 10.0
    else:
        cand_model = cand_dir / "PGVisualIconDetector.mlmodelc"
        size_limit = MAX_MODEL_MB
    # Convergence must be judged on the images the model was actually evaluated on (gold only).
    eval_gold = int(eval_summary.get("eval_gold_images", 0))
    verdict = evaluate_convergence(eval_summary, eval_gold, state)

    promoted = False
    model_mb = dir_size_mb(cand_model)
    dst_model = args.export_dir / "PGVisualIconDetector.mlmodelc"
    gates_ok = proc.returncode == 0 and verdict["min_gate_passed"] and cand_model.exists() and model_mb <= size_limit
    guard_ok, guard_note = promotion_allowed(
        float(verdict["macro_f1"]),
        "vision_flywheel",
        installed_model_exists=dst_model.exists(),
        state_has_best=bool(state.get("best_model_path")),
    )
    if gates_ok and not guard_ok:
        output["promotion_blocked"] = guard_note
        print(f"PROMOTION BLOCKED: {guard_note}", file=sys.stderr)
    # `improved` compares against the (resettable) flywheel state; `guard_ok` compares against the metrics
    # persisted for the model that is actually installed, so a reset state can no longer demote production.
    first_install = not state.get("best_model_path") and not dst_model.exists()
    if gates_ok and guard_ok and (verdict["improved"] or first_install):
        atomic_replace_dir(cand_model, dst_model)
        runner_res = (Path(__file__).resolve().parents[2] / "Peregrine" / "peregrine-runner" / "resources").resolve()
        if dst_model.resolve().parent == runner_res:
            save_production_metrics(
                "vision_flywheel",
                float(verdict["macro_f1"]),
                {"close_f1": float(verdict["close_f1"]), "model_path": str(dst_model)},
            )
        state["best_macro_f1"] = verdict["macro_f1"]
        state["best_close_f1"] = verdict["close_f1"]
        state["best_model_path"] = str(dst_model)
        promoted = True

    state["plateau_streak"] = verdict["plateau_streak"]
    state["pending_new_images"] = 0
    if verdict["converged"]:
        state["status"] = "converged"
        state["converged_reason"] = verdict["converged_reason"]

    state.setdefault("history", []).append({
        "timestamp": utc_now(),
        "train_labeled": train_labeled,
        "val_labeled": val_labeled,
        "eval_images": eval_summary.get("eval_images", 0),
        "eval_gold_images": eval_gold,
        "gold_ratio": eval_summary.get("gold_ratio", 0.0),
        "quantize_mode": eval_summary.get("quantize_mode", args.quantize),
        "quantize_delta": eval_summary.get("quantize_delta", {}),
        "macro_f1": verdict["macro_f1"],
        "close_f1": verdict["close_f1"],
        "model_mb": round(model_mb, 2),
        "promoted": promoted,
        "converged": verdict["converged"],
    })
    save_state(args.state, state)

    output["train"] = {
        "promoted": promoted,
        "quantize_mode": eval_summary.get("quantize_mode", args.quantize),
        "quantize_delta": eval_summary.get("quantize_delta", {}),
        "gold_ratio": eval_summary.get("gold_ratio", 0.0),
        "model_mb": round(model_mb, 2),
        "verdict": verdict,
        "best_model_path": state.get("best_model_path", ""),
    }
    output["status"] = state["status"]
    print(json.dumps(output, indent=2, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
