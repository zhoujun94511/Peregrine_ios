#!/usr/bin/env python3
"""Extract and deduplicate iPhone screenshots from peregrine-shots.zip archives
into a ready-to-annotate YOLO dataset for PGVisualIconDetector (Path 2).

Outputs:
  <out>/
    classes.txt
    dataset.yaml
    manifest.json
    images/{train,val}/<run>__<shot>.jpg
    labels/{train,val}/<run>__<shot>.txt   (empty placeholders unless --no-empty-labels)
"""

from __future__ import annotations

import argparse
import glob
import hashlib
import io
import json
import random
import zipfile
from pathlib import Path

from taxonomy import V1_CLASSES, get_classes

CANONICAL_CLASSES = V1_CLASSES

try:
    from PIL import Image  # type: ignore

    HAS_PIL = True
except ImportError:
    HAS_PIL = False


def compute_dhash(raw_bytes: bytes) -> int | None:
    if not HAS_PIL:
        return None
    try:
        with Image.open(io.BytesIO(raw_bytes)) as img:
            gray = img.convert("L").resize((9, 8))
            pixels = list(gray.getdata())
        bits = 0
        for row in range(8):
            offset = row * 9
            for col in range(8):
                bits = (bits << 1) | (1 if pixels[offset + col] > pixels[offset + col + 1] else 0)
        return bits
    except (OSError, ValueError, TypeError, AttributeError):
        return None


def hamming_distance(a: int, b: int) -> int:
    return (a ^ b).bit_count()


class _DirShots:
    """ZipFile-like view of an un-zipped `peregrine-shots/` folder.

    A run killed by the host watchdog never reaches the Runner's `finish()` zip step, but the pull step
    still copies the plain `peregrine-shots/` folder (with `raw/` and `index.jsonl`). Reading it the
    same way as the archive keeps those frames usable.
    """

    def __init__(self, root: Path):
        self.root = root

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False

    def namelist(self) -> list[str]:
        base = self.root.name
        return sorted(f"{base}/{p.relative_to(self.root).as_posix()}" for p in self.root.rglob("*") if p.is_file())

    def read(self, name: str) -> bytes:
        rel = name.split("/", 1)[1] if "/" in name else name
        target = (self.root / rel).resolve()
        if self.root.resolve() not in target.parents:
            raise ValueError(f"path escapes shots folder: {name}")
        return target.read_bytes()


def open_shots(path: Path):
    """Open a peregrine-shots.zip or an un-zipped peregrine-shots/ folder."""
    return _DirShots(path) if path.is_dir() else zipfile.ZipFile(path, "r")


def discover_shot_sources(zip_glob: str) -> list[Path]:
    """Zips matching the glob, plus folder-only runs (e.g. watchdog-aborted) that have no zip."""
    sources = {Path(p) for p in glob.glob(zip_glob)}
    if zip_glob.endswith(".zip"):
        for p in glob.glob(zip_glob[:-len(".zip")]):
            folder = Path(p)
            if folder.is_dir() and not folder.with_suffix(".zip").exists():
                sources.add(folder)
    return sorted(sources)


def assign_splits(
    items: list[tuple[str, str]],
    val_count: int,
    rng: random.Random,
    pinned_splits: dict[str, str] | None = None,
) -> list[str]:
    """Leakage-safe split: whole runs go to val (or, for a single run, one contiguous time block).

    Consecutive frames of one run are near-duplicates that dHash dedup cannot fully remove, so random
    per-frame splitting would put almost the same screen into both train and val.
    """
    n = len(items)
    splits = ["train"] * n
    if n == 0:
        return splits
    pinned = pinned_splits or {}
    runs: dict[str, list[int]] = {}
    for i, (run_id, _stem) in enumerate(items):
        runs.setdefault(run_id, []).append(i)

    taken = 0
    unpinned: list[str] = []
    for run_id in sorted(runs):
        if run_id in pinned and pinned[run_id] in ("train", "val"):
            sp = pinned[run_id]
            for i in runs[run_id]:
                splits[i] = sp
            if sp == "val":
                taken += len(runs[run_id])
        else:
            unpinned.append(run_id)

    if val_count <= 0 or taken >= val_count:
        return splits
    if len(unpinned) >= 2 or (len(unpinned) == 1 and len(runs) >= 2):
        rng.shuffle(unpinned)
        limit = unpinned[:-1] if (taken == 0 and len(runs) == len(unpinned)) else unpinned
        for run_id in limit:
            if taken >= val_count:
                break
            for i in runs[run_id]:
                splits[i] = "val"
            taken += len(runs[run_id])
        return splits
    if len(runs) == 1 and not pinned:
        ordered = sorted(range(n), key=lambda i: items[i][1])
        for i in ordered[-val_count:]:
            splits[i] = "val"
    return splits


def _read_bundle_id_for_source(zp: Path) -> str | None:
    """Resolve the tested app's bundle_id from sibling peregrine-events.jsonl (task_start.result)."""
    device_dir = zp.parent if zp.parent.name == "device" else zp.parent
    ev = device_dir / "peregrine-events.jsonl"
    if not ev.exists():
        return None
    try:
        with ev.open("r", encoding="utf-8", errors="ignore") as f:
            for _ in range(10):
                line = f.readline()
                if not line:
                    break
                row = json.loads(line)
                if row.get("event_type") == "task_start" and row.get("result"):
                    return str(row["result"])
    except (OSError, UnicodeError, json.JSONDecodeError, TypeError, ValueError, AttributeError, KeyError):
        return None
    return None


def extract_dataset(
    zip_paths: list[Path],
    output_dir: Path,
    max_per_run: int,
    total_limit: int,
    val_ratio: float,
    dhash_threshold: int,
    seed: int,
    create_empty_labels: bool,
    raw_only: bool = False,
    clean: bool = False,
    split_by: str = "app",
    taxonomy: str = "v1",
) -> dict:
    classes = get_classes(taxonomy)
    rng = random.Random(seed)
    pinned_splits: dict[str, str] = {}
    splits_file = output_dir / "app_splits.json"
    if splits_file.exists():
        try:
            pinned_splits.update({str(k): str(v) for k, v in json.loads(splits_file.read_text(encoding="utf-8")).items()})
        except (OSError, UnicodeError, json.JSONDecodeError, TypeError, ValueError, AttributeError):
            pass
    elif (output_dir / "manifest.json").exists():
        try:
            prev = json.loads((output_dir / "manifest.json").read_text(encoding="utf-8"))
            for it in prev.get("items") or []:
                g, sp = it.get("group"), it.get("split")
                if g and sp in ("train", "val"):
                    pinned_splits.setdefault(str(g), str(sp))
        except (OSError, UnicodeError, json.JSONDecodeError, TypeError, ValueError, AttributeError, KeyError):
            pass
    if clean:
        # Remove stale frames/labels from a previous extraction (labels_gold/ is never touched).
        for split in ("train", "val"):
            for sub in ("images", "labels"):
                d = output_dir / sub / split
                if d.exists():
                    for f in d.iterdir():
                        if f.is_file():
                            f.unlink()
    for split in ("train", "val"):
        (output_dir / "images" / split).mkdir(parents=True, exist_ok=True)
        (output_dir / "labels" / split).mkdir(parents=True, exist_ok=True)

    seen_sha256: set[str] = set()
    seen_dhashes: list[int] = []
    selected: list[tuple[str, str, str, bytes, str, bool, dict | None]] = []  # (group_key, run_id, stem, data, ext, is_raw, meta)
    skipped_dup = 0
    total_scanned = 0
    raw_archives = 0
    annotated_archives = 0

    for zp in zip_paths:
        run_id = zp.parent.parent.name if zp.parent.name == "device" else zp.stem
        bundle_id = _read_bundle_id_for_source(zp) if split_by == "app" else None
        group_key = bundle_id or run_id
        per_run_kept = 0
        with open_shots(zp) as zf:
            idx_map: dict[str, dict] = {}
            idx_members = [n for n in zf.namelist() if n.endswith("index.jsonl")]
            if idx_members:
                try:
                    for line in zf.read(idx_members[0]).decode("utf-8", errors="ignore").splitlines():
                        line = line.strip()
                        if not line:
                            continue
                        row = json.loads(line)
                        f_name = row.get("file") or ""
                        if f_name:
                            idx_map[Path(f_name).stem] = {
                                "act": row.get("act", ""),
                                "target": row.get("target", []),
                                "text": row.get("text", ""),
                                "source": row.get("source", ""),
                                "activity": row.get("activity", ""),
                                "screen_size": row.get("screen_size", []),
                            }
                except (OSError, KeyError, TypeError, ValueError, AttributeError, json.JSONDecodeError, UnicodeError):
                    idx_map = {}
            all_imgs = sorted(
                n for n in zf.namelist()
                if not n.endswith("/") and n.lower().endswith((".jpg", ".jpeg", ".png"))
            )
            raw_imgs = [n for n in all_imgs if "/raw/" in f"/{n.lstrip('./')}"]
            if raw_imgs:
                members = raw_imgs
                is_raw_archive = True
                raw_archives += 1
            else:
                if raw_only:
                    continue
                members = all_imgs
                is_raw_archive = False
                annotated_archives += 1
            # Stride evenly if archive has more images than max_per_run * 3
            if max_per_run > 0 and len(members) > max_per_run * 3:
                step = max(1, len(members) // (max_per_run * 2))
                members = members[::step]
            for name in members:
                if max_per_run > 0 and per_run_kept >= max_per_run:
                    break
                if total_limit > 0 and len(selected) >= total_limit:
                    break
                total_scanned += 1
                data = zf.read(name)
                if len(data) < 2048:
                    continue
                digest = hashlib.sha256(data).hexdigest()
                if digest in seen_sha256:
                    skipped_dup += 1
                    continue
                dh = compute_dhash(data)
                if dh is not None:
                    if any(hamming_distance(dh, prev) <= dhash_threshold for prev in seen_dhashes):
                        skipped_dup += 1
                        continue
                    seen_dhashes.append(dh)
                seen_sha256.add(digest)
                stem = Path(name).stem
                ext = Path(name).suffix.lower() or ".jpg"
                selected.append((group_key, run_id, stem, data, ext, is_raw_archive, idx_map.get(stem)))
                per_run_kept += 1
        if total_limit > 0 and len(selected) >= total_limit:
            break

    val_count = max(1, int(round(len(selected) * val_ratio))) if len(selected) >= 5 else 0
    splits = assign_splits([(s[0], s[2]) for s in selected], val_count, rng, pinned_splits=pinned_splits if split_by == "app" else None)
    if split_by == "app":
        for idx, (group_key, *_rest) in enumerate(selected):
            pinned_splits.setdefault(group_key, splits[idx])
        splits_file.write_text(json.dumps(pinned_splits, indent=2, sort_keys=True), encoding="utf-8")
    actual_val_count = sum(1 for sp in splits if sp == "val")
    manifest_rows = []
    shot_meta: dict[str, dict] = {}

    for idx, (group_key, run_id, stem, data, ext, is_raw_archive, meta) in enumerate(selected):
        split = splits[idx]
        out_name = f"{run_id}__{stem}{ext}"
        img_path = output_dir / "images" / split / out_name
        img_path.write_bytes(data)
        lbl_path = output_dir / "labels" / split / f"{run_id}__{stem}.txt"
        if create_empty_labels and not lbl_path.exists():
            lbl_path.write_text("", encoding="utf-8")
        if meta:
            shot_meta[f"{split}/{run_id}__{stem}"] = meta
        manifest_rows.append({
            "group": group_key,
            "run_id": run_id,
            "source_stem": stem,
            "split": split,
            "raw": is_raw_archive,
            "image": str(img_path.relative_to(output_dir)),
            "label": str(lbl_path.relative_to(output_dir)),
        })

    if shot_meta:
        (output_dir / "shot_meta.json").write_text(json.dumps(shot_meta, indent=2, ensure_ascii=False), encoding="utf-8")

    (output_dir / "classes.txt").write_text("\n".join(classes) + "\n", encoding="utf-8")
    yaml_lines = [
        f"path: {output_dir.resolve()}",
        "train: images/train",
        "val: images/val",
        f"nc: {len(classes)}",
        "names:",
    ] + [f"  {i}: {name}" for i, name in enumerate(classes)]
    (output_dir / "dataset.yaml").write_text("\n".join(yaml_lines) + "\n", encoding="utf-8")

    summary = {
        "archives_scanned": len(zip_paths),
        "raw_archives": raw_archives,
        "annotated_archives": annotated_archives,
        "raw_only": raw_only,
        "images_scanned": total_scanned,
        "duplicates_skipped": skipped_dup,
        "images_exported": len(selected),
        "split_by": split_by,
        "taxonomy": taxonomy,
        "train_count": len(selected) - actual_val_count,
        "val_count": actual_val_count,
        "dhash_enabled": HAS_PIL,
        "classes": list(classes),
        "items": manifest_rows,
    }
    (output_dir / "manifest.json").write_text(json.dumps(summary, indent=2, ensure_ascii=False), encoding="utf-8")
    return summary


def main() -> int:
    parser = argparse.ArgumentParser(description="Extract deduplicated frames from peregrine-shots.zip for Path 2 training.")
    parser.add_argument(
        "--glob",
        dest="glob_pattern",
        default="tools/launch/.local/rounds/*/device/peregrine-shots.zip",
        help="Glob pattern for peregrine-shots.zip archives",
    )
    parser.add_argument("--zips", nargs="*", type=Path, help="Explicit zip paths (overrides --glob)")
    parser.add_argument("--output", type=Path, default=Path("tools/vision/.local/dataset"), help="Output YOLO dataset directory")
    parser.add_argument("--max-per-run", type=int, default=60, help="Max deduplicated images kept per run archive")
    parser.add_argument("--total-limit", type=int, default=800, help="Total image cap across all archives (0=unlimited)")
    parser.add_argument("--val-ratio", type=float, default=0.15, help="Validation split ratio")
    parser.add_argument("--dhash-threshold", type=int, default=6, help="dHash Hamming threshold for near-duplicate removal")
    parser.add_argument("--seed", type=int, default=42, help="Deterministic shuffle seed")
    parser.add_argument("--no-empty-labels", action="store_true", help="Do not create empty .txt label files")
    parser.add_argument("--raw-only", action="store_true", help="Only extract unannotated raw/*.jpg frames (skip debug-annotated archives)")
    parser.add_argument("--clean", action="store_true", help="Delete previously extracted images/labels (not labels_gold) before extracting, preventing stale train/val duplicates")
    parser.add_argument("--split-by", choices=("run", "app"), default="app", help="Group train/val splits by app bundle_id (default, unseen-app holdout) or by run_id")
    parser.add_argument("--taxonomy", choices=("v1", "v2"), default="v1", help="Class taxonomy (v1=7 icon classes, v2=15 general UI + safety classes)")
    args = parser.parse_args()

    zip_paths = sorted(args.zips) if args.zips else discover_shot_sources(args.glob_pattern)
    if not zip_paths:
        print(f"No shot archives found matching: {args.glob_pattern}")
        return 1

    summary = extract_dataset(
        zip_paths=zip_paths,
        output_dir=args.output,
        max_per_run=args.max_per_run,
        total_limit=args.total_limit,
        val_ratio=args.val_ratio,
        dhash_threshold=args.dhash_threshold,
        seed=args.seed,
        create_empty_labels=not args.no_empty_labels,
        raw_only=args.raw_only,
        clean=args.clean,
        split_by=args.split_by,
        taxonomy=args.taxonomy,
    )
    print(
        f"Extracted {summary['images_exported']} images "
        f"(train={summary['train_count']}, val={summary['val_count']}, "
        f"scanned={summary['images_scanned']}, dup_skipped={summary['duplicates_skipped']}, "
        f"dhash={summary['dhash_enabled']}) -> {args.output}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
