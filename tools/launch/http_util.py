#!/usr/bin/env python3
"""Shared stdlib HTTP/TLS helper with strict macOS Keychain ``curl`` fallback.

Centralizes TLS context resolution, SSL certificate error detection, JSON/form
POST requests, and atomic file downloads so ``suite_runner.py``, ``build_fetch.py``,
``vlm_audit.py``, and ``issue_draft.py`` share one battle-tested implementation.
"""
from __future__ import annotations

import json
import os
import ssl
import subprocess
import tempfile
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path
from typing import Any


def _run_curl_with_headers(
    base_cmd: list[str],
    headers: dict[str, str],
    *,
    input_bytes: bytes | None = None,
) -> subprocess.CompletedProcess[bytes]:
    """Run curl passing headers via a 0600 temp file so secrets never appear in argv/ps."""
    header_path = ""
    try:
        cmd = list(base_cmd)
        if headers:
            fd, header_path = tempfile.mkstemp(prefix="pg-http-hdr-", suffix=".txt")
            with os.fdopen(fd, "w", encoding="utf-8") as handle:
                for k, v in headers.items():
                    handle.write(f"{k}: {v}\n")
            cmd += ["-H", "@" + header_path]
        return subprocess.run(cmd, input=input_bytes, stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False)
    finally:
        if header_path:
            try:
                os.unlink(header_path)
            except OSError:
                pass


def tls_context():
    """Return system/Keychain SSLContext via ``core.system_ssl_context()`` when available."""
    try:
        import core
        return core.system_ssl_context()
    except (ImportError, OSError, AttributeError, ValueError, ssl.SSLError):
        return None


def is_ssl_cert_error(exc: BaseException) -> bool:
    """Detect Python SSL certificate verification failures (e.g. macOS missing root CA)."""
    reason = getattr(exc, "reason", None)
    if isinstance(exc, ssl.SSLError) or isinstance(reason, ssl.SSLError):
        return True
    low = str(exc).lower()
    return "certificate_verify_failed" in low or "certificate" in low or "ssl:" in low


def post_raw(
    url: str,
    data: bytes,
    headers: dict[str, str],
    *,
    timeout: float = 30.0,
) -> tuple[int, str, bool]:
    """POST ``data`` to ``url``; returns ``(http_status, body_text, used_curl)``.

    Falls back to system ``curl`` ONLY on SSL certificate verification errors
    (strict TLS verification remains enabled in ``curl``).
    """
    req = urllib.request.Request(url, data=data, headers=headers, method="POST")
    try:
        with urllib.request.urlopen(req, timeout=timeout, context=tls_context()) as resp:
            return int(resp.status), resp.read().decode("utf-8", errors="replace"), False
    except (urllib.error.URLError, OSError) as exc:
        if not is_ssl_cert_error(exc):
            raise
        cmd = [
            "curl", "-fsS",
            "--max-time", str(int(max(1, round(timeout)))),
            "-X", "POST",
            "--data-binary", "@-",
            url,
        ]
        proc = _run_curl_with_headers(cmd, headers, input_bytes=data)
        if proc.returncode != 0:
            err = proc.stderr.decode("utf-8", errors="ignore").strip()[:200]
            raise RuntimeError(f"curl POST failed ({proc.returncode}): {err}") from exc
        return 200, proc.stdout.decode("utf-8", errors="replace"), True


def post_json(
    url: str,
    payload: dict[str, Any],
    headers: dict[str, str] | None = None,
    *,
    timeout: float = 30.0,
) -> dict[str, Any]:
    """POST a JSON payload and parse the JSON response."""
    hdrs = {"Content-Type": "application/json; charset=utf-8"}
    if headers:
        hdrs.update(headers)
    data = json.dumps(payload, ensure_ascii=False).encode("utf-8")
    _, body, _ = post_raw(url, data, hdrs, timeout=timeout)
    return json.loads(body) if body.strip() else {}


def post_form_json(
    url: str,
    fields: dict[str, str],
    headers: dict[str, str] | None = None,
    *,
    timeout: float = 30.0,
) -> dict[str, Any]:
    """POST an ``application/x-www-form-urlencoded`` body and parse the JSON response."""
    hdrs = {"Content-Type": "application/x-www-form-urlencoded"}
    if headers:
        hdrs.update(headers)
    data = urllib.parse.urlencode(fields).encode("utf-8")
    _, body, _ = post_raw(url, data, hdrs, timeout=timeout)
    return json.loads(body) if body.strip() else {}


def download_file(
    url: str,
    dest: Path,
    *,
    headers: dict[str, str] | None = None,
    timeout: float = 300.0,
) -> Path:
    """Download ``url`` atomically to ``dest`` with strict ``curl`` TLS fallback."""
    dest = Path(dest)
    dest.parent.mkdir(parents=True, exist_ok=True)
    tmp = dest.with_suffix(dest.suffix + ".tmp")
    hdrs = dict(headers or {})
    req = urllib.request.Request(url, headers=hdrs, method="GET")
    try:
        with urllib.request.urlopen(req, timeout=timeout, context=tls_context()) as resp, open(tmp, "wb") as out:
            while True:
                chunk = resp.read(1024 * 256)
                if not chunk:
                    break
                out.write(chunk)
        os.replace(tmp, dest)
        return dest
    except (urllib.error.URLError, OSError) as exc:
        if tmp.exists():
            try:
                tmp.unlink()
            except OSError:
                pass
        if not is_ssl_cert_error(exc):
            raise
        cmd = ["curl", "-fsSL", "--max-time", str(int(max(1, round(timeout)))), "-o", str(tmp), url]
        proc = _run_curl_with_headers(cmd, hdrs)
        if proc.returncode != 0:
            if tmp.exists():
                try:
                    tmp.unlink()
                except OSError:
                    pass
            err = proc.stderr.decode("utf-8", errors="ignore").strip()[:200]
            raise RuntimeError(f"curl download failed ({proc.returncode}): {err}") from exc
        os.replace(tmp, dest)
        return dest
