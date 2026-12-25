#!/usr/bin/env python3
"""Cross-run defect fingerprint ledger for Peregrine nightly suites.

Tracks stable signatures for crashes and visual defects across rounds so
nightly webhooks and HTML suite reports highlight **NEW** regressions while
flagging recurring unresolved issues as **KNOWN (xN)** to prevent alert fatigue.
"""
from __future__ import annotations

import hashlib
import json
import os
import re
from pathlib import Path
from typing import Any

from fsutil import atomic_write_text, file_lock


def _sig_hash(raw: str) -> str:
    return hashlib.sha1(raw.encode("utf-8", errors="ignore")).hexdigest()[:12]


def _normalize_frame(frame: str) -> str:
    """Strip volatile hex addresses and offsets so identical symbolicated frames cluster cleanly."""
    cleaned = re.sub(r"0x[0-9a-fA-F]+", "0xADDR", str(frame or "").strip())
    cleaned = re.sub(r"\s+", " ", cleaned)
    return cleaned[:120]


def _extract_top_frames_from_md(text: str, limit: int = 3) -> list[str]:
    frames: list[str] = []
    for line in text.splitlines():
        s = line.strip()
        if re.match(r"^(?:#\d+|\d+\s+\S+|-\s+\d+\s+)", s):
            norm = _normalize_frame(re.sub(r"^(?:#\d+|-\s+|\d+\s+)", "", s))
            if norm:
                frames.append(norm)
            if len(frames) >= limit:
                break
    return frames


def extract_round_defects(round_dir: Path, bundle_id: str = "") -> list[dict[str, str]]:
    """Extract normalized defect entries ({signature, bundle_id, kind, title}) from a round."""
    round_dir = Path(round_dir)
    run_id = round_dir.name
    bid = bundle_id or run_id
    found: list[dict[str, str]] = []
    seen_local: set[str] = set()

    # 1. Crashes from crash-summary.json or crash-report.md
    crash_json = round_dir / "crash" / "crash-summary.json"
    crash_md = round_dir / "crash" / "crash-report.md"
    if crash_json.is_file():
        try:
            cj = json.loads(crash_json.read_text(encoding="utf-8"))
            groups = cj.get("groups") or []
            if isinstance(groups, list) and groups:
                for g in groups:
                    g_kind = str(g.get("kind") or "crash").strip().lower()
                    if g_kind == "jetsam":
                        continue
                    kind = "hang" if g_kind == "hang" else "crash"
                    exc = str(g.get("exception") or g.get("type") or kind).strip()
                    raw_frames = g.get("top_frames") or g.get("frames") or []
                    if isinstance(raw_frames, list) and raw_frames:
                        norm_frames = [_normalize_frame(str(f)) for f in raw_frames[:3] if str(f).strip()]
                        frame_key = " > ".join(norm_frames)
                        display_frame = norm_frames[0] if norm_frames else ""
                    else:
                        fallback_frame = str(g.get("top_frame") or g.get("frame") or "").strip()
                        if not fallback_frame:
                            raw_sig = str(g.get("signature") or "").strip()
                            if " | " in raw_sig:
                                fallback_frame = raw_sig.split(" | ", 1)[1].strip()
                        display_frame = _normalize_frame(fallback_frame)
                        frame_key = display_frame
                    sig = _sig_hash(f"{bid}|{kind}|{exc}|{frame_key}")
                    if sig not in seen_local:
                        seen_local.add(sig)
                        found.append({
                            "signature": sig,
                            "bundle_id": bid,
                            "kind": kind,
                            "title": f"{exc} @ {display_frame}" if display_frame else exc,
                            "stack_key": frame_key,
                        })
            elif int(cj.get("crashes") or 0) > 0:
                sig = _sig_hash(f"{bid}|crash|generic")
                seen_local.add(sig)
                found.append({"signature": sig, "bundle_id": bid, "kind": "crash", "title": "Crash detected"})
            if int(cj.get("jetsam") or 0) > 0:
                sig = _sig_hash(f"{bid}|jetsam")
                if sig not in seen_local:
                    seen_local.add(sig)
                    found.append({"signature": sig, "bundle_id": bid, "kind": "jetsam", "title": "Jetsam OOM"})
        except (OSError, UnicodeError, json.JSONDecodeError, TypeError, ValueError, AttributeError, KeyError):
            pass
    elif crash_md.is_file():
        text = crash_md.read_text(encoding="utf-8", errors="ignore")
        m_c = re.search(r"crashes?\s*[:=]\s*(\d+)", text, flags=re.IGNORECASE)
        if m_c and int(m_c.group(1)) > 0:
            m_exc = re.search(r"(EXC_[A-Z_]+|SIG[A-Z]+)", text)
            exc = m_exc.group(1) if m_exc else "crash"
            top_frames = _extract_top_frames_from_md(text, limit=3)
            frame_key = " > ".join(top_frames)
            sig = _sig_hash(f"{bid}|crash|{exc}|{frame_key}" if frame_key else f"{bid}|crash|{exc}")
            seen_local.add(sig)
            found.append({
                "signature": sig,
                "bundle_id": bid,
                "kind": "crash",
                "title": f"{exc} @ {top_frames[0]}" if top_frames else exc,
                "stack_key": frame_key,
            })

    # 2. Visual defects from visual-defects.json and optional vlm-ui-defects.json
    for vfname, prefix in (("visual-defects.json", "visual"), ("vlm-ui-defects.json", "vlm")):
        vd_path = round_dir / vfname
        if vd_path.is_file():
            try:
                vd = json.loads(vd_path.read_text(encoding="utf-8"))
                for item in vd.get("defects") or []:
                    kind = str(item.get("kind") or "visual_defect")
                    detail = str(item.get("detail") or "")
                    # Strip step/number volatility for stable cross-run grouping
                    norm_detail = re.sub(r"\d+(?:\.\d+)?", "#", detail)[:80]
                    sig = _sig_hash(f"{bid}|{prefix}|{kind}|{norm_detail}")
                    if sig not in seen_local:
                        seen_local.add(sig)
                        found.append({
                            "signature": sig,
                            "bundle_id": bid,
                            "kind": f"{prefix}:{kind}",
                            "title": f"{kind}: {detail[:60]}",
                        })
            except (OSError, UnicodeError, json.JSONDecodeError, TypeError, ValueError, AttributeError, KeyError):
                pass

    # 3. Performance regressions: memory leak curve & sustained low-FPS hitches
    repro_path = round_dir / "repro-cases.json"
    mem_diag: dict[str, Any] | None = None
    hitches: list[dict[str, Any]] = []
    if repro_path.is_file():
        try:
            rc = json.loads(repro_path.read_text(encoding="utf-8"))
            if isinstance(rc.get("memory_diagnosis"), dict):
                mem_diag = rc["memory_diagnosis"]
            if isinstance(rc.get("sustained_hitches"), list):
                hitches = [h for h in rc["sustained_hitches"] if isinstance(h, dict)]
        except (OSError, UnicodeError, json.JSONDecodeError, TypeError, ValueError, AttributeError, KeyError):
            pass
    if mem_diag is None and (round_dir / "device" / "perf-process.jsonl").is_file():
        try:
            import memory_diagnose as _md
            mem_diag = _md.diagnose_round(round_dir)
        except (OSError, ImportError, TypeError, ValueError, KeyError, AttributeError):
            mem_diag = None
    if mem_diag:
        for seg in mem_diag.get("segments") or []:
            if seg.get("kind") == "leak_suspect":
                sig = _sig_hash(f"{bid}|memory|leak_suspect")
                if sig not in seen_local:
                    seen_local.add(sig)
                    found.append({
                        "signature": sig,
                        "bundle_id": bid,
                        "kind": "memory:leak_suspect",
                        "title": (
                            f"疑似内存泄漏 (+{float(seg.get('slope_mb_per_min') or 0):.1f} MiB/min, "
                            f"底线 +{float(seg.get('floor_rise_mb') or 0):.1f} MiB, 峰值 {float(seg.get('peak_mb') or 0):.1f} MiB)"
                        ),
                    })
                break
    for h in hitches:
        act = str(h.get("act") or "").strip()
        activity = str(h.get("activity") or "").strip()
        sig = _sig_hash(f"{bid}|perf:hitch|{activity}|{act}")
        if sig not in seen_local:
            seen_local.add(sig)
            found.append({
                "signature": sig,
                "bundle_id": bid,
                "kind": "perf:hitch",
                "title": str(h.get("title") or "严重持续掉帧") + (f" @ {activity}" if activity else ""),
            })

    return found


def _load_ledger_state(ledger_path: Path) -> dict[str, dict[str, Any]]:
    """Load the ledger; a corrupt file is moved aside (never silently reset) so history is not lost."""
    ledger_path = Path(ledger_path)
    if not ledger_path.is_file():
        return {}
    try:
        loaded = json.loads(ledger_path.read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        backup = ledger_path.with_name(ledger_path.name + ".corrupt-%d" % int(__import__("time").time()))
        try:
            ledger_path.replace(backup)
        except OSError:
            pass
        print(f"[defect-ledger] unreadable ledger moved to {backup.name}: {exc}", file=__import__("sys").stderr)
        return {}
    return loaded if isinstance(loaded, dict) else {}


def _default_auto_resolve_threshold() -> int:
    raw = str(os.environ.get("PEREGRINE_LEDGER_AUTO_RESOLVE", "3")).strip()
    try:
        return max(0, int(raw))
    except ValueError:
        return 3


def update_ledger(
    rounds: list[tuple[Path, str]],
    ledger_path: Path,
    *,
    write: bool = True,
    auto_resolve_after: int | None = None,
) -> dict[str, Any]:
    """Update the persistent ledger under an exclusive lock (safe against Web UI triage and parallel suites)."""
    with file_lock(ledger_path):
        return _update_ledger_unlocked(
            rounds,
            ledger_path,
            write=write,
            auto_resolve_after=auto_resolve_after,
        )


def _update_ledger_unlocked(
    rounds: list[tuple[Path, str]],
    ledger_path: Path,
    *,
    write: bool = True,
    auto_resolve_after: int | None = None,
) -> dict[str, Any]:
    """Update persistent defect ledger and classify each round's defects as new vs known vs resolved."""
    ledger_path = Path(ledger_path)
    state = _load_ledger_state(ledger_path)
    resolve_threshold = _default_auto_resolve_threshold() if auto_resolve_after is None else max(0, int(auto_resolve_after))

    new_defects: list[dict[str, Any]] = []
    known_defects: list[dict[str, Any]] = []
    reopened_defects: list[dict[str, Any]] = []
    resolved_defects: list[dict[str, Any]] = []
    by_run: dict[str, dict[str, int]] = {}

    for round_dir, bid in rounds:
        run_id = round_dir.name
        items = extract_round_defects(round_dir, bundle_id=bid)
        seen_sigs: set[str] = set()
        run_new = 0
        run_known = 0
        run_reopened = 0
        run_resolved = 0
        from models import resolve_app_name
        for item in items:
            sig = item["signature"]
            seen_sigs.add(sig)
            prev = state.get(sig)
            app_name = resolve_app_name(item["bundle_id"], item.get("app_name") or "")
            if prev is None:
                entry = {
                    "signature": sig,
                    "bundle_id": item["bundle_id"],
                    "app_name": app_name,
                    "kind": item["kind"],
                    "title": item["title"],
                    "stack_key": item.get("stack_key", ""),
                    "status": "open",
                    "first_seen": run_id,
                    "last_seen": run_id,
                    "seen_count": 1,
                    "clean_streak": 0,
                }
                state[sig] = entry
                new_defects.append(entry)
                run_new += 1
            else:
                if app_name and not prev.get("app_name"):
                    prev["app_name"] = app_name
                prev_status = str(prev.get("status") or "open")
                was_closed = prev_status in ("fixed", "resolved")
                prev["clean_streak"] = 0
                if prev.get("last_seen") != run_id:
                    prev["seen_count"] = int(prev.get("seen_count") or 1) + 1
                    prev["last_seen"] = run_id
                    if item.get("title"):
                        prev["title"] = item["title"]
                if "status" not in prev:
                    prev["status"] = "open"
                if was_closed:
                    prev["status"] = "open"
                    prev["reopened_at"] = run_id
                    reopened_defects.append(dict(prev))
                    run_reopened += 1
                else:
                    known_defects.append(dict(prev))
                    run_known += 1

        # Optional auto-resolve: open defects for this bundle_id not seen for N consecutive clean runs.
        if resolve_threshold > 0 and bid:
            for sig, prev in state.items():
                if sig in seen_sigs:
                    continue
                if str(prev.get("bundle_id") or "") != bid:
                    continue
                if str(prev.get("status") or "open") != "open":
                    continue
                if prev.get("last_seen") == run_id or prev.get("last_clean_run") == run_id:
                    continue
                streak = int(prev.get("clean_streak") or 0) + 1
                prev["clean_streak"] = streak
                prev["last_clean_run"] = run_id
                if streak >= resolve_threshold:
                    prev["status"] = "resolved"
                    prev["resolved_at"] = run_id
                    resolved_defects.append(dict(prev))
                    run_resolved += 1

        by_run[run_id] = {
            "new": run_new,
            "known": run_known,
            "reopened": run_reopened,
            "resolved": run_resolved,
        }

    if write:
        atomic_write_text(ledger_path, json.dumps(state, ensure_ascii=False, indent=2) + "\n")

    return {
        "new_count": len(new_defects),
        "known_count": len(known_defects),
        "reopened_count": len(reopened_defects),
        "resolved_count": len(resolved_defects),
        "new_defects": new_defects,
        "known_defects": known_defects,
        "reopened_defects": reopened_defects,
        "resolved_defects": resolved_defects,
        "by_run": by_run,
    }


VALID_DEFECT_STATUSES = ("open", "fixed", "resolved", "ignored")


def set_defect_status(ledger_path: Path, signature: str, status: str) -> dict[str, Any]:
    """Update a defect's triage status (open / fixed / ignored) in the persistent ledger."""
    if status not in VALID_DEFECT_STATUSES:
        raise ValueError(f"invalid status {status!r}; expected one of {VALID_DEFECT_STATUSES}")
    ledger_path = Path(ledger_path)
    if not ledger_path.is_file():
        raise FileNotFoundError(f"defect ledger not found: {ledger_path}")
    with file_lock(ledger_path):
        state = _load_ledger_state(ledger_path)
        if signature not in state:
            raise KeyError(f"defect signature not found: {signature}")
        state[signature]["status"] = status
        atomic_write_text(ledger_path, json.dumps(state, ensure_ascii=False, indent=2) + "\n")
        return dict(state[signature])
