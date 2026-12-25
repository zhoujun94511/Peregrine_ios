#!/usr/bin/env python3
"""Deterministic label-hygiene cleaner for Peregrine V2 vision training sets.

Fixes known auto-prelabel noise patterns on non-gold ``run-*`` frames while
strictly preserving 100% of ``labels_gold/``, ``ios1k__``, and ``mv__`` ground truth:

  1. Reverts noisy CLIP-upgraded ``more_menu`` and ``play_pause`` boxes on non-gold
     ``run-*`` frames back to ``icon_button`` (clean ground truth from GOLD / iOS-1K / MV
     is preserved untouched).
  2. Strips status-bar leakage boxes (``cy < 0.042`` and ``bh < 0.045``).
  3. Reverts geometrically impossible non-gold ``run-*`` rare boxes back to ``icon_button``:
     - ``close_icon`` in bottom tab bar (``cy > 0.88``) or oversized (``bw > 0.13`` or ``bh > 0.07``)
     - ``back_icon`` outside top-left nav band (``cx > 0.30`` or ``cy > 0.20``)
     - ``skip_icon`` oversized (``bw > 0.28`` or ``bh > 0.08``)
  4. Deduplicates same-class overlapping boxes (IoU >= 0.85).
"""
from __future__ import annotations

import argparse
import collections
import json
import shutil
import sys
from pathlib import Path
from typing import Any


def _iou(a: tuple[float, float, float, float], b: tuple[float, float, float, float]) -> float:
    ax1, ay1, ax2, ay2 = a[0] - a[2] / 2, a[1] - a[3] / 2, a[0] + a[2] / 2, a[1] + a[3] / 2
    bx1, by1, bx2, by2 = b[0] - b[2] / 2, b[1] - b[3] / 2, b[0] + b[2] / 2, b[1] + b[3] / 2
    ix1, iy1 = max(ax1, bx1), max(ay1, by1)
    ix2, iy2 = min(ax2, bx2), min(ay2, by2)
    inter = max(0.0, ix2 - ix1) * max(0.0, iy2 - iy1)
    if inter <= 0.0:
        return 0.0
    union = max(1e-9, a[2] * a[3] + b[2] * b[3] - inter)
    return inter / union


def clean_train_labels(dataset_dir: Path, *, backup: bool = True, dry_run: bool = False) -> dict[str, Any]:
    ds = Path(dataset_dir)
    classes = [ln.strip() for ln in (ds / "classes.txt").read_text(encoding="utf-8").splitlines() if ln.strip()]
    cid = {c: i for i, c in enumerate(classes)}
    icon_id = cid["icon_button"]
    lbl_dir = ds / "labels" / "train"
    gold_stems = {p.stem for p in (ds / "labels_gold" / "train").glob("*.txt")}

    if backup and not dry_run:
        backup_dir = ds / "labels_train_backup_before_clean"
        if not backup_dir.exists():
            shutil.copytree(lbl_dir, backup_dir)

    stats: collections.Counter[str] = collections.Counter()
    files_changed = 0

    for lbl_path in sorted(lbl_dir.glob("*.txt")):
        stem = lbl_path.stem
        if stem in gold_stems:
            stats["skipped_gold_files"] += 1
            continue
        is_run = stem.startswith("run-")
        rows: list[tuple[int, float, float, float, float]] = []
        changed = False
        for raw in lbl_path.read_text(encoding="utf-8", errors="ignore").splitlines():
            pts = raw.strip().split()
            if len(pts) < 5:
                continue
            try:
                c = int(float(pts[0]))
                cx, cy, bw, bh = float(pts[1]), float(pts[2]), float(pts[3]), float(pts[4])
            except ValueError:
                continue
            if c < 0 or c >= len(classes) or bw <= 0 or bh <= 0:
                changed = True
                stats["dropped_invalid"] += 1
                continue
            cname = classes[c]

            # Status-bar leakage filter (applies to non-gold auto labels)
            if is_run and cy < 0.042 and bh < 0.045:
                changed = True
                stats["dropped_status_bar"] += 1
                continue

            if is_run:
                if cname == "more_menu":
                    c = icon_id
                    changed = True
                    stats["reverted_run_more_menu"] += 1
                elif cname == "play_pause":
                    c = icon_id
                    changed = True
                    stats["reverted_run_play_pause"] += 1
                elif cname == "close_icon" and (cy > 0.88 or bw > 0.13 or bh > 0.07):
                    c = icon_id
                    changed = True
                    stats["reverted_bad_close_icon"] += 1
                elif cname == "back_icon" and (cx > 0.30 or cy > 0.20):
                    c = icon_id
                    changed = True
                    stats["reverted_bad_back_icon"] += 1
                elif cname == "skip_icon" and (bw > 0.28 or bh > 0.08):
                    c = icon_id
                    changed = True
                    stats["reverted_bad_skip_icon"] += 1

            # Deduplicate near-identical same-class boxes
            if any(ec == c and _iou((ecx, ecy, ebw, ebh), (cx, cy, bw, bh)) >= 0.85 for ec, ecx, ecy, ebw, ebh in rows):
                changed = True
                stats["dropped_dup_box"] += 1
                continue
            rows.append((c, cx, cy, bw, bh))

        if changed:
            files_changed += 1
            if not dry_run:
                content = "\n".join(f"{c} {cx:.6f} {cy:.6f} {bw:.6f} {bh:.6f}" for c, cx, cy, bw, bh in rows)
                lbl_path.write_text((content + "\n") if content else "", encoding="utf-8")

    return {
        "dataset": str(ds),
        "dry_run": dry_run,
        "files_changed": files_changed,
        "stats": dict(sorted(stats.items())),
    }


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--dataset", type=Path, default=Path("tools/vision/.local/dataset_v2"))
    ap.add_argument("--no-backup", action="store_true")
    ap.add_argument("--dry-run", action="store_true")
    args = ap.parse_args(argv)
    res = clean_train_labels(args.dataset, backup=not args.no_backup, dry_run=args.dry_run)
    print(json.dumps(res, ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
