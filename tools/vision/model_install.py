"""Crash-safe installation of compiled CoreML models plus a persisted production-metrics floor.

Two problems this module removes from the promotion path:

* ``rmtree(dst); copytree(src, dst)`` leaves the production ``.mlmodelc`` missing or truncated if the process
  dies in between. ``atomic_replace_dir`` stages next to the destination, validates, then swaps with ``rename``.
* The "monotonic promotion" guard used to depend only on the flywheel state file; if that file was reset the
  first candidate was promoted unconditionally. ``production_metrics.json`` keeps the installed model's metrics
  independently so a regression can never be installed silently.
"""
from __future__ import annotations

import json
import os
import shutil
import tempfile
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

PRODUCTION_METRICS_PATH = Path(
    os.environ.get("PEREGRINE_PRODUCTION_METRICS") or (Path(__file__).resolve().parent / "production_model_metrics.json")
)
# Every valid compiled CoreML model directory contains this file.
REQUIRED_MLMODELC_FILE = "coremldata.bin"


def atomic_replace_dir(src: Path | str, dst: Path | str, *, required_file: str | None = REQUIRED_MLMODELC_FILE) -> None:
    """Replace directory ``dst`` with a copy of ``src`` so that ``dst`` is never missing or partial.

    The copy is staged beside ``dst`` (same filesystem, so ``os.rename`` is atomic) and validated first;
    the previous version is kept as ``.old`` until the swap succeeded and is restored if it fails.
    """
    src, dst = Path(src), Path(dst)
    if not src.is_dir():
        raise FileNotFoundError(f"model source missing: {src}")
    dst.parent.mkdir(parents=True, exist_ok=True)
    stage = dst.with_name(dst.name + ".staging")
    backup = dst.with_name(dst.name + ".old")
    for leftover in (stage, backup):
        if leftover.exists():
            shutil.rmtree(leftover)
    shutil.copytree(src, stage)
    if required_file and not (stage / required_file).is_file():
        shutil.rmtree(stage, ignore_errors=True)
        raise RuntimeError(f"staged model is incomplete (missing {required_file}); production model left untouched")
    had_old = dst.exists()
    try:
        if had_old:
            os.rename(dst, backup)
        os.rename(stage, dst)
    except BaseException:
        if had_old and backup.exists() and not dst.exists():
            os.rename(backup, dst)
        shutil.rmtree(stage, ignore_errors=True)
        raise
    shutil.rmtree(backup, ignore_errors=True)


def _read_all(target: Path) -> dict[str, Any]:
    try:
        data = json.loads(target.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}
    return data if isinstance(data, dict) else {}


def load_production_metrics(source: str, path: Path | None = None) -> dict[str, Any] | None:
    """Metrics of the installed model recorded by ``source`` (each tool computes macro F1 its own way,
    so floors are tracked per source and never compared across tools)."""
    record = _read_all(Path(path or PRODUCTION_METRICS_PATH)).get(source)
    if isinstance(record, dict) and isinstance(record.get("macro_f1"), (int, float)):
        return record
    return None


def save_production_metrics(source: str, macro_f1: float, extra: dict[str, Any] | None = None, path: Path | None = None) -> None:
    target = Path(path or PRODUCTION_METRICS_PATH)
    all_records = _read_all(target)
    record: dict[str, Any] = {
        "macro_f1": float(macro_f1),
        "installed_at": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
    }
    record.update(extra or {})
    all_records[source] = record
    target.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(prefix=target.name + ".", suffix=".tmp", dir=str(target.parent))
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            json.dump(all_records, handle, indent=2, sort_keys=True)
            handle.write("\n")
        os.replace(tmp, target)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def promotion_allowed(candidate_macro_f1: float, source: str, *, installed_model_exists: bool, state_has_best: bool) -> tuple[bool, str]:
    """Independent monotonic guard.

    * metrics recorded for the installed model -> the candidate must strictly beat them;
    * an installed model exists but nothing records how good it is -> refuse (unless explicitly overridden),
      instead of the old "first candidate always wins" behaviour;
    * nothing installed yet -> allowed.
    """
    recorded = load_production_metrics(source)
    if recorded is not None:
        floor = float(recorded["macro_f1"])
        if candidate_macro_f1 > floor + 1e-6:
            return True, ""
        return False, f"candidate macro_f1 {candidate_macro_f1:.4f} does not beat installed {floor:.4f}"
    if installed_model_exists and not state_has_best:
        if os.environ.get("PEREGRINE_ALLOW_UNVERIFIED_PROMOTION") == "1":
            return True, "override: unverified baseline"
        return False, (
            "an installed model exists but its metrics are unknown (flywheel state was reset?); "
            "refusing to overwrite it. Re-evaluate it, record its metrics, or set PEREGRINE_ALLOW_UNVERIFIED_PROMOTION=1"
        )
    return True, ""
