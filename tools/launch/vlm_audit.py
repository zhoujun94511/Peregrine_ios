#!/usr/bin/env python3
"""Optional offline VLM semantic UI defect auditor for completed Peregrine rounds.

Zero runtime impact on device exploration: runs *after* a round finishes, samples up to
``max_frames`` deduplicated screenshots from ``device/peregrine-shots.zip``, and asks a
multimodal VLM (OpenAI-compatible or native Gemini) to flag high-confidence UI defects
that deterministic pixel checks cannot see:

  - ``text_truncation``  : clipped/ellipsized critical labels or buttons
  - ``layout_overlap``   : text or controls visibly overlapping each other
  - ``broken_image``     : broken image icon / blank image placeholder where content belongs
  - ``placeholder_text`` : raw ``null``, ``NaN``, ``undefined``, ``TODO``, or template keys
  - ``untranslated_copy``: mixed untranslated raw keys / wrong language strings
  - ``loading_stuck``    : spinner/skeleton persisting on an otherwise empty content area

Credentials are read strictly from environment variables (never hardcoded):
  - ``PEREGRINE_VLM_API_KEY`` (or ``GEMINI_API_KEY`` / ``OPENAI_API_KEY``)
  - ``PEREGRINE_VLM_BASE_URL`` (optional; enables OpenAI-compatible endpoint)
  - ``PEREGRINE_VLM_MODEL`` (optional; defaults to ``gemini-3.5-flash-lite`` or ``gpt-4o-mini``)
  - ``PEREGRINE_VLM_PROVIDER`` (optional: ``openai`` | ``gemini`` | ``auto``)
"""
from __future__ import annotations

import argparse
import base64
import io
import json
import os
import re
import ssl
import subprocess
import sys
import urllib.error
import urllib.request
import zipfile
from pathlib import Path, PurePosixPath
from typing import Any

LAUNCH_DIR = Path(__file__).resolve().parent
if str(LAUNCH_DIR) not in sys.path:
    sys.path.insert(0, str(LAUNCH_DIR))

import http_util
from fsutil import atomic_write_text

try:
    from PIL import Image  # type: ignore
except ImportError:  # pragma: no cover
    Image = None

VALID_VLM_KINDS = (
    "text_truncation",
    "layout_overlap",
    "broken_image",
    "placeholder_text",
    "untranslated_copy",
    "loading_stuck",
)

SYSTEM_PROMPT = (
    "You are a strict iOS QA visual auditor. Inspect the mobile app screenshot and report ONLY "
    "clear, high-confidence UI defects from these 6 categories: "
    "text_truncation, layout_overlap, broken_image, placeholder_text, untranslated_copy, loading_stuck. "
    "Ignore normal design aesthetics, ads, or minor spacing preferences. "
    "If the screen looks normal, return {\"defects\": []}. "
    "Reply ONLY with valid JSON: {\"defects\": [{\"kind\": \"...\", \"severity\": \"warn|high\", "
    "\"detail\": \"concise Chinese or English explanation\", \"region\": \"top|middle|bottom|full\"}]}."
)


_tls_context = http_util.tls_context
_is_ssl_cert_error = http_util.is_ssl_cert_error


def resolve_vlm_config(
    *,
    provider: str = "",
    model: str = "",
    base_url: str = "",
    api_key: str = "",
) -> dict[str, str]:
    """Resolve VLM provider/endpoint/model/key from arguments and environment variables."""
    prov = (provider or os.environ.get("PEREGRINE_VLM_PROVIDER") or "auto").strip().lower()
    burl = (base_url or os.environ.get("PEREGRINE_VLM_BASE_URL") or "").strip().rstrip("/")
    key = (api_key or os.environ.get("PEREGRINE_VLM_API_KEY") or "").strip()
    gem_key = os.environ.get("GEMINI_API_KEY", "").strip()
    oai_key = os.environ.get("OPENAI_API_KEY", "").strip()

    if prov == "auto":
        if burl or oai_key:
            prov = "openai"
        elif gem_key:
            prov = "gemini"
        elif key:
            prov = "openai" if burl else "gemini"
        else:
            prov = "none"

    if prov == "openai":
        key = key or oai_key
        burl = burl or "https://api.openai.com/v1"
        mdl = (model or os.environ.get("PEREGRINE_VLM_MODEL") or "gpt-4o-mini").strip()
    elif prov == "gemini":
        key = key or gem_key
        burl = burl or "https://generativelanguage.googleapis.com/v1beta"
        mdl = (model or os.environ.get("PEREGRINE_VLM_MODEL") or "gemini-3.5-flash-lite").strip()
    else:
        mdl = ""

    return {"provider": prov, "base_url": burl, "model": mdl, "api_key": key}


def _downscale_jpeg(img_bytes: bytes, max_edge: int = 768) -> tuple[bytes, str]:
    if Image is None or not img_bytes:
        return img_bytes, "image/jpeg"
    try:
        with Image.open(io.BytesIO(img_bytes)) as im:
            im = im.convert("RGB")
            w, h = im.size
            if max(w, h) > max_edge:
                scale = max_edge / float(max(w, h))
                im = im.resize((max(1, int(round(w * scale))), max(1, int(round(h * scale)))))
            buf = io.BytesIO()
            im.save(buf, format="JPEG", quality=78, optimize=True)
            return buf.getvalue(), "image/jpeg"
    except (OSError, ValueError, TypeError, AttributeError):
        return img_bytes, "image/jpeg"


def sample_round_frames(round_dir: Path, max_frames: int = 12) -> list[dict[str, Any]]:
    """Select up to ``max_frames`` deduplicated representative screenshots from ``peregrine-shots.zip``."""
    round_dir = Path(round_dir)
    zip_path = round_dir / "device" / "peregrine-shots.zip"
    if not zip_path.is_file():
        return []

    records: list[dict[str, Any]] = []
    try:
        zf_ctx = zipfile.ZipFile(zip_path, "r")
    except (zipfile.BadZipFile, OSError):
        return []
    with zf_ctx as zf:
        names = set(zf.namelist())
        meta_by_file: dict[str, dict[str, Any]] = {}
        raw_preferred: list[tuple[str, dict[str, Any]]] = []
        jsonl_name = next((n for n in sorted(names) if n.endswith("index.jsonl")), None)
        if jsonl_name is not None:
            for line in zf.read(jsonl_name).decode("utf-8", errors="ignore").splitlines():
                line = line.strip()
                if not line:
                    continue
                try:
                    it = json.loads(line)
                except ValueError:
                    continue
                if not isinstance(it, dict):
                    continue
                prefix = str(PurePosixPath(jsonl_name).parent)
                picked_member = None
                for key in ("raw_file", "file"):
                    val = str(it.get(key) or "").strip()
                    if not val:
                        continue
                    meta_by_file[val] = it
                    meta_by_file[PurePosixPath(val).name] = it
                    candidate = val if val in names else (f"{prefix}/{val}" if prefix and prefix != "." else val)
                    if candidate in names and picked_member is None:
                        picked_member = candidate
                if picked_member is not None:
                    raw_preferred.append((picked_member, it))
        else:
            for meta_name in ("index.json", "shots.json", "manifest.json"):
                if meta_name in names:
                    try:
                        raw = json.loads(zf.read(meta_name).decode("utf-8", errors="ignore"))
                        items = raw if isinstance(raw, list) else raw.get("shots") or raw.get("frames") or []
                        for it in items:
                            if isinstance(it, dict) and it.get("file"):
                                meta_by_file[str(it["file"])] = it
                    except (OSError, KeyError, TypeError, ValueError, AttributeError, json.JSONDecodeError, UnicodeError):
                        pass
                    break

        if raw_preferred:
            img_entries = raw_preferred
        else:
            img_entries = [
                (n, meta_by_file.get(n) or meta_by_file.get(Path(n).name) or {})
                for n in sorted(names)
                if not n.endswith("/") and Path(n).suffix.lower() in (".jpg", ".jpeg", ".png")
            ]
        seen_fp: set[str] = set()
        candidates: list[dict[str, Any]] = []
        for idx, (member, meta) in enumerate(img_entries):
            info = zf.getinfo(member)
            if info.file_size <= 0 or info.file_size > 12 * 1024 * 1024:
                continue
            fp = str(meta.get("fingerprint") or meta.get("screen_signature") or "").strip()
            if fp:
                if fp in seen_fp:
                    continue
                seen_fp.add(fp)
            step = meta.get("step")
            if step is None:
                m_step = re.search(r"(\d+)", Path(member).stem)
                step = int(m_step.group(1)) if m_step else idx + 1
            candidates.append({
                "file": member,
                "step": int(step),
                "activity": str(meta.get("activity") or "").strip(),
            })

        if not candidates:
            return []

        cap = max(1, int(max_frames))
        if len(candidates) <= cap:
            chosen = candidates
        else:
            stride = (len(candidates) - 1) / float(cap - 1) if cap > 1 else 1.0
            chosen = [candidates[int(round(i * stride))] for i in range(cap)]

        for item in chosen:
            raw_bytes = zf.read(item["file"])
            jpeg_bytes, mime = _downscale_jpeg(raw_bytes)
            records.append({
                "file": item["file"],
                "step": item["step"],
                "activity": item["activity"],
                "mime": mime,
                "bytes": jpeg_bytes,
            })
    return records


def _post_json(url: str, payload: dict[str, Any], headers: dict[str, str], timeout: float = 45.0) -> dict[str, Any]:
    return http_util.post_json(url, payload, headers=headers, timeout=timeout)


def parse_vlm_defect_text(raw_text: str) -> list[dict[str, str]]:
    """Extract normalized defect dicts from VLM JSON/markdown-fenced response text."""
    s = str(raw_text or "").strip()
    if not s:
        return []
    m_fence = re.search(r"```(?:json)?\s*(\{.*?\})\s*```", s, flags=re.DOTALL)
    if m_fence:
        s = m_fence.group(1)
    else:
        m_obj = re.search(r"(\{.*\})", s, flags=re.DOTALL)
        if m_obj:
            s = m_obj.group(1)
    try:
        parsed = json.loads(s)
    except ValueError:
        return []
    items = parsed.get("defects") if isinstance(parsed, dict) else parsed
    if not isinstance(items, list):
        return []
    out: list[dict[str, str]] = []
    for it in items:
        if not isinstance(it, dict):
            continue
        kind = str(it.get("kind") or "").strip().lower()
        if kind not in VALID_VLM_KINDS:
            continue
        detail = str(it.get("detail") or "").strip()
        if not detail:
            continue
        sev = str(it.get("severity") or "warn").strip().lower()
        if sev not in ("warn", "high"):
            sev = "warn"
        region = str(it.get("region") or "full").strip().lower()
        out.append({"kind": kind, "severity": sev, "detail": detail[:220], "region": region})
    return out


def query_vlm_for_frame(
    frame: dict[str, Any],
    cfg: dict[str, str],
    *,
    timeout: float = 45.0,
) -> list[dict[str, str]]:
    """Call the configured OpenAI-compatible or Gemini VLM endpoint for a single screenshot."""
    b64 = base64.b64encode(frame["bytes"]).decode("ascii")
    mime = frame.get("mime") or "image/jpeg"
    prov = cfg["provider"]

    if prov == "openai":
        url = f"{cfg['base_url']}/chat/completions"
        payload = {
            "model": cfg["model"],
            "temperature": 0.0,
            "max_tokens": 400,
            "messages": [
                {"role": "system", "content": SYSTEM_PROMPT},
                {
                    "role": "user",
                    "content": [
                        {"type": "text", "text": f"Inspect this iOS screenshot (step {frame.get('step')}, activity={frame.get('activity') or 'unknown'})."},
                        {"type": "image_url", "image_url": {"url": f"data:{mime};base64,{b64}"}},
                    ],
                },
            ],
        }
        headers = {
            "Content-Type": "application/json",
            "Authorization": f"Bearer {cfg['api_key']}",
        }
        resp = _post_json(url, payload, headers, timeout=timeout)
        choices = resp.get("choices") or []
        content = ((choices[0].get("message") or {}).get("content") or "") if choices else ""
        return parse_vlm_defect_text(content)

    if prov == "gemini":
        url = f"{cfg['base_url']}/models/{cfg['model']}:generateContent"
        payload = {
            "systemInstruction": {"parts": [{"text": SYSTEM_PROMPT}]},
            "contents": [{
                "parts": [
                    {"text": f"Inspect this iOS screenshot (step {frame.get('step')}, activity={frame.get('activity') or 'unknown'})."},
                    {"inlineData": {"mimeType": mime, "data": b64}},
                ],
            }],
            "generationConfig": {"temperature": 0.0, "responseMimeType": "application/json"},
        }
        headers = {"Content-Type": "application/json", "x-goog-api-key": cfg["api_key"]}
        resp = _post_json(url, payload, headers, timeout=timeout)
        cands = resp.get("candidates") or []
        parts = ((cands[0].get("content") or {}).get("parts") or []) if cands else []
        text = "".join(str(p.get("text") or "") for p in parts if isinstance(p, dict))
        return parse_vlm_defect_text(text)

    raise ValueError(f"unsupported VLM provider: {prov}")


def audit_round_with_vlm(
    round_dir: Path,
    *,
    max_frames: int = 12,
    provider: str = "",
    model: str = "",
    base_url: str = "",
    api_key: str = "",
    write_json: bool = True,
    timeout: float = 45.0,
) -> dict[str, Any]:
    """Run optional offline VLM semantic UI audit on a completed round directory."""
    round_dir = Path(round_dir)
    cfg = resolve_vlm_config(provider=provider, model=model, base_url=base_url, api_key=api_key)
    if cfg["provider"] == "none" or not cfg["api_key"]:
        return {
            "run_id": round_dir.name,
            "status": "skipped",
            "reason": "missing VLM API key (set PEREGRINE_VLM_API_KEY, GEMINI_API_KEY, or OPENAI_API_KEY)",
            "inspected_frames": 0,
            "total_defects": 0,
            "counts_by_kind": {},
            "defects": [],
        }

    frames = sample_round_frames(round_dir, max_frames=max_frames)
    if not frames:
        return {
            "run_id": round_dir.name,
            "status": "skipped",
            "reason": "no screenshots found in device/peregrine-shots.zip",
            "inspected_frames": 0,
            "total_defects": 0,
            "counts_by_kind": {},
            "defects": [],
        }

    defects: list[dict[str, Any]] = []
    counts_by_kind: dict[str, int] = {}
    errors: list[str] = []
    seen_keys: set[tuple[str, str]] = set()

    for fr in frames:
        try:
            findings = query_vlm_for_frame(fr, cfg, timeout=timeout)
        except (OSError, RuntimeError, ValueError, TypeError, KeyError, AttributeError, urllib.error.URLError, TimeoutError) as exc:
            errors.append(f"{fr['file']}: {exc}")
            continue
        for f in findings:
            norm_detail = re.sub(r"\d+(?:\.\d+)?", "#", f["detail"])[:80]
            dedup = (f["kind"], norm_detail)
            if dedup in seen_keys:
                continue
            seen_keys.add(dedup)
            entry = {
                "kind": f["kind"],
                "source": "vlm",
                "severity": f["severity"],
                "step": fr["step"],
                "file": fr["file"],
                "activity": fr["activity"],
                "region": f["region"],
                "detail": f["detail"],
            }
            defects.append(entry)
            counts_by_kind[f["kind"]] = counts_by_kind.get(f["kind"], 0) + 1

    result = {
        "run_id": round_dir.name,
        "status": "ok" if not errors or defects else "partial",
        "provider": cfg["provider"],
        "model": cfg["model"],
        "inspected_frames": len(frames),
        "total_defects": len(defects),
        "counts_by_kind": counts_by_kind,
        "defects": defects,
        "errors": errors[:10],
    }
    if write_json:
        atomic_write_text(round_dir / "vlm-ui-defects.json", json.dumps(result, ensure_ascii=False, indent=2) + "\n")
    return result


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("round_dir", type=Path, help="Completed round directory (run-*)")
    ap.add_argument("--max-frames", type=int, default=12)
    ap.add_argument("--provider", default="")
    ap.add_argument("--model", default="")
    ap.add_argument("--base-url", default="")
    ap.add_argument("--no-write", action="store_true")
    args = ap.parse_args(argv)
    res = audit_round_with_vlm(
        args.round_dir,
        max_frames=args.max_frames,
        provider=args.provider,
        model=args.model,
        base_url=args.base_url,
        write_json=not args.no_write,
    )
    print(json.dumps(res, ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
