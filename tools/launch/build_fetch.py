#!/usr/bin/env python3
"""Optional pre-suite iOS build fetcher (local .ipa/.app/.xcarchive, Pgyer, URL, or custom hook).

Resolves the latest testable build for a suite entry before ``cli.py run`` executes,
so regression runs always target the newest release candidate instead of a stale build
already sitting on the device.

Supported sources per suite entry (or global ``--ipa-dir`` / ``PEREGRINE_IPA_DIR``):
  1. Explicit local ``ipa`` path (``.ipa``, ``.app``, or ``.xcarchive``)
  2. ``fetch_cmd`` custom shell/CLI hook printing a local ``.ipa``/``.app``/``.xcarchive`` path
  3. ``pgyer_app_key`` / ``pgyer_shortcut`` via Pgyer API v2 (requires ``PGYER_API_KEY`` env var)
  4. ``ipa_url`` direct HTTPS artifact URL (optional ``PEREGRINE_BUILD_AUTH_HEADER`` env var)
  5. ``ipa_dir`` local folder (or Xcode ``~/Library/Developer/Xcode/Archives``) scanned by Info.plist

Zero third-party dependencies; uses ``core.system_ssl_context()`` with ``curl`` fallback.
"""
from __future__ import annotations

import json
import os
import plistlib
import re
import shlex
import ssl
import subprocess
import urllib.error
import urllib.parse
import urllib.request
import zipfile
from dataclasses import dataclass
from pathlib import Path
from typing import Any

import http_util

LAUNCH_DIR = Path(__file__).resolve().parent
DEFAULT_BUILDS_DIR = LAUNCH_DIR / ".local" / "builds"


@dataclass
class BuildArtifact:
    path: Path
    source: str
    bundle_id: str = ""
    short_version: str = ""
    build_version: str = ""
    dsym_path: Path | None = None
    skipped_same_version: bool = False

    @property
    def version_label(self) -> str:
        if self.short_version and self.build_version and self.build_version != self.short_version:
            return f"{self.short_version} ({self.build_version})"
        return self.short_version or self.build_version or ""


_tls_context = http_util.tls_context
_is_ssl_cert_error = http_util.is_ssl_cert_error


def _safe_slug(text: str) -> str:
    cleaned = re.sub(r"[^A-Za-z0-9._-]+", "_", str(text or "").strip()).strip("._")
    return cleaned or "artifact"


def resolve_installable_path(raw_path: Path) -> tuple[Path, Path | None]:
    """Resolve ``.ipa`` / ``.app`` / ``.xcarchive`` into ``(installable_path, dsym_dir_or_none)``."""
    target = Path(raw_path).expanduser().resolve()
    if not target.exists():
        raise FileNotFoundError(f"build artifact not found: {raw_path}")
    if target.suffix.lower() == ".xcarchive" and target.is_dir():
        apps_dir = target / "Products" / "Applications"
        apps = sorted(apps_dir.glob("*.app")) if apps_dir.is_dir() else []
        if not apps:
            raise ValueError(f"no .app bundle found inside xcarchive: {target}")
        dsyms_dir = target / "dSYMs"
        dsym_found = dsyms_dir if dsyms_dir.is_dir() and any(dsyms_dir.glob("*.dSYM")) else None
        return apps[0], dsym_found
    return target, None


def inspect_artifact_metadata(raw_path: Path) -> dict[str, Any]:
    """Read CFBundleIdentifier / version metadata from ``.ipa``, ``.app``, or ``.xcarchive``."""
    target = Path(raw_path).expanduser().resolve()
    dsym_path: Path | None = None
    info: dict[str, Any] = {}

    if target.suffix.lower() == ".xcarchive" and target.is_dir():
        installable, dsym_path = resolve_installable_path(target)
        plist_path = installable / "Info.plist"
        if plist_path.is_file():
            info = plistlib.loads(plist_path.read_bytes())
        elif (target / "Info.plist").is_file():
            arc_info = plistlib.loads((target / "Info.plist").read_bytes())
            app_props = arc_info.get("ApplicationProperties") or {}
            info = {
                "CFBundleIdentifier": app_props.get("CFBundleIdentifier", ""),
                "CFBundleShortVersionString": app_props.get("CFBundleShortVersionString", ""),
                "CFBundleVersion": app_props.get("CFBundleVersion", ""),
            }
        target_for_install = installable
    elif target.suffix.lower() == ".app" and target.is_dir():
        plist_path = target / "Info.plist"
        if plist_path.is_file():
            info = plistlib.loads(plist_path.read_bytes())
        target_for_install = target
    elif target.suffix.lower() == ".ipa" and target.is_file():
        with zipfile.ZipFile(target, "r") as zf:
            plist_members = [
                n for n in zf.namelist()
                if re.match(r"^Payload/[^/]+\.app/Info\.plist$", n)
            ]
            if plist_members:
                info = plistlib.loads(zf.read(plist_members[0]))
        target_for_install = target
    else:
        raise ValueError(f"unsupported build artifact: {target}")

    return {
        "install_path": target_for_install,
        "dsym_path": dsym_path,
        "bundle_id": str(info.get("CFBundleIdentifier") or "").strip(),
        "short_version": str(info.get("CFBundleShortVersionString") or "").strip(),
        "build_version": str(info.get("CFBundleVersion") or "").strip(),
        "mtime": target.stat().st_mtime,
    }


def _version_sort_key(meta: dict[str, Any]) -> tuple[float, tuple[int, ...]]:
    """Prefer newest file mtime, breaking ties by numeric build/short version."""
    nums: list[int] = []
    for raw in (meta.get("short_version") or "", meta.get("build_version") or ""):
        for part in re.findall(r"\d+", str(raw)):
            nums.append(int(part))
    return (float(meta.get("mtime") or 0.0), tuple(nums))


def find_latest_local_build(bundle_id: str, search_dir: Path) -> BuildArtifact | None:
    """Scan ``search_dir`` for ``.ipa`` / ``.app`` / ``.xcarchive`` matching ``bundle_id``."""
    root = Path(search_dir).expanduser().resolve()
    if not root.is_dir():
        return None

    candidates: list[Path] = []
    # Walk up to depth 3 (covers flat ipa dirs and ~/Library/Developer/Xcode/Archives/YYYY-MM-DD/*.xcarchive).
    def _walk(folder: Path, depth: int) -> None:
        if depth > 3:
            return
        try:
            items = sorted(folder.iterdir())
        except OSError:
            return
        for item in items:
            low = item.name.lower()
            if low.endswith(".ipa") and item.is_file():
                candidates.append(item)
            elif (low.endswith(".app") or low.endswith(".xcarchive")) and item.is_dir():
                candidates.append(item)
            elif item.is_dir() and not item.name.startswith("."):
                _walk(item, depth + 1)

    _walk(root, 0)
    matched: list[dict[str, Any]] = []
    for cand in candidates:
        try:
            meta = inspect_artifact_metadata(cand)
        except (OSError, ValueError, KeyError, TypeError, zipfile.BadZipFile, plistlib.InvalidFileException):
            continue
        if meta.get("bundle_id") == bundle_id:
            matched.append(meta)

    if not matched:
        return None
    matched.sort(key=_version_sort_key, reverse=True)
    best = matched[0]
    return BuildArtifact(
        path=best["install_path"],
        source=f"local:{root}",
        bundle_id=best["bundle_id"],
        short_version=best["short_version"],
        build_version=best["build_version"],
        dsym_path=best["dsym_path"],
    )


def _http_post_form_json(url: str, fields: dict[str, str], timeout: float = 30.0) -> dict[str, Any]:
    return http_util.post_form_json(url, fields, timeout=timeout)


def _download_file(url: str, dest: Path, *, auth_header: str = "", timeout: float = 300.0) -> Path:
    headers: dict[str, str] = {"User-Agent": "Peregrine-BuildFetch/1.0"}
    if auth_header:
        if ":" in auth_header:
            k, v = auth_header.split(":", 1)
            headers[k.strip()] = v.strip()
        else:
            headers["Authorization"] = auth_header.strip()
    return http_util.download_file(url, dest, headers=headers, timeout=timeout)


def fetch_pgyer_build(
    bundle_id: str,
    *,
    api_key: str,
    app_key: str = "",
    shortcut: str = "",
    cache_dir: Path = DEFAULT_BUILDS_DIR,
    timeout: float = 300.0,
) -> BuildArtifact:
    """Query Pgyer API v2 for the latest build and download its .ipa (cached by buildKey)."""
    if not api_key:
        raise ValueError("PGYER_API_KEY is required to fetch builds from Pgyer")
    if not app_key and not shortcut:
        raise ValueError("pgyer_app_key or pgyer_shortcut is required")

    if app_key:
        meta_resp = _http_post_form_json(
            "https://www.pgyer.com/apiv2/app/view",
            {"_api_key": api_key, "appKey": app_key},
            timeout=30.0,
        )
    else:
        meta_resp = _http_post_form_json(
            "https://www.pgyer.com/apiv2/app/getByShortcut",
            {"_api_key": api_key, "buildShortcutUrl": shortcut},
            timeout=30.0,
        )

    if int(meta_resp.get("code", -1)) != 0:
        raise RuntimeError(f"pgyer API error {meta_resp.get('code')}: {meta_resp.get('message') or ''}")
    data = meta_resp.get("data") or {}
    build_key = str(data.get("buildKey") or "").strip()
    if not build_key:
        raise RuntimeError("pgyer response missing buildKey")
    short_ver = str(data.get("buildVersion") or "").strip()
    build_ver = str(data.get("buildBuildVersion") or "").strip()
    target_bid = str(data.get("buildIdentifier") or bundle_id).strip()

    app_cache = Path(cache_dir) / _safe_slug(bundle_id)
    dest = app_cache / f"pgyer-{_safe_slug(build_key)}.ipa"
    if not dest.is_file() or dest.stat().st_size == 0:
        dl_url = str(data.get("downloadURL") or "").strip()
        if not dl_url:
            dl_url = (
                "https://www.pgyer.com/apiv2/app/install?"
                + urllib.parse.urlencode({"_api_key": api_key, "buildKey": build_key})
            )
        _download_file(dl_url, dest, timeout=timeout)

    try:
        meta = inspect_artifact_metadata(dest)
        short_ver = meta.get("short_version") or short_ver
        build_ver = meta.get("build_version") or build_ver
        target_bid = meta.get("bundle_id") or target_bid
    except (OSError, ValueError, KeyError, TypeError, zipfile.BadZipFile, plistlib.InvalidFileException):
        pass

    return BuildArtifact(
        path=dest,
        source=f"pgyer:{build_key}",
        bundle_id=target_bid,
        short_version=short_ver,
        build_version=build_ver,
    )


def fetch_url_build(
    bundle_id: str,
    url: str,
    *,
    auth_header: str = "",
    cache_dir: Path = DEFAULT_BUILDS_DIR,
    timeout: float = 300.0,
) -> BuildArtifact:
    """Download a direct HTTPS .ipa artifact into the local cache."""
    parsed = urllib.parse.urlparse(url)
    if parsed.scheme not in ("http", "https"):
        raise ValueError(f"unsupported ipa_url scheme: {url}")
    fname = Path(parsed.path).name or "latest.ipa"
    if not fname.lower().endswith(".ipa"):
        fname = _safe_slug(fname) + ".ipa"
    dest = Path(cache_dir) / _safe_slug(bundle_id) / _safe_slug(fname)
    _download_file(url, dest, auth_header=auth_header, timeout=timeout)
    meta = inspect_artifact_metadata(dest)
    return BuildArtifact(
        path=meta["install_path"],
        source=f"url:{url}",
        bundle_id=meta.get("bundle_id") or bundle_id,
        short_version=meta.get("short_version") or "",
        build_version=meta.get("build_version") or "",
        dsym_path=meta.get("dsym_path"),
    )


def run_fetch_command(
    bundle_id: str,
    cmd_spec: str | list[str],
    *,
    cache_dir: Path = DEFAULT_BUILDS_DIR,
    timeout: float = 300.0,
) -> BuildArtifact:
    """Invoke a user-supplied command that outputs the local .ipa/.app/.xcarchive path."""
    argv = list(cmd_spec) if isinstance(cmd_spec, (list, tuple)) else shlex.split(str(cmd_spec))
    if not argv:
        raise ValueError("empty fetch_cmd")
    env = dict(os.environ)
    env["PEREGRINE_BUNDLE_ID"] = bundle_id
    env["PEREGRINE_BUILDS_DIR"] = str(Path(cache_dir).resolve())
    proc = subprocess.run(argv, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, env=env, timeout=timeout, check=False)
    if proc.returncode != 0:
        err = (proc.stderr or proc.stdout or "").strip().splitlines()
        raise RuntimeError(f"fetch_cmd exit {proc.returncode}: {err[-1] if err else ''}")
    lines = [ln.strip() for ln in (proc.stdout or "").splitlines() if ln.strip()]
    if not lines:
        raise RuntimeError("fetch_cmd returned empty stdout (expected path to .ipa/.app/.xcarchive)")
    artifact_path = Path(lines[-1]).expanduser().resolve()
    meta = inspect_artifact_metadata(artifact_path)
    return BuildArtifact(
        path=meta["install_path"],
        source="cmd",
        bundle_id=meta.get("bundle_id") or bundle_id,
        short_version=meta.get("short_version") or "",
        build_version=meta.get("build_version") or "",
        dsym_path=meta.get("dsym_path"),
    )


def device_installed_version(udid: str | None, bundle_id: str) -> tuple[str, str]:
    """Return ``(short_version, build_version)`` installed on device, or ``("", "")`` if unavailable."""
    if not udid:
        return "", ""
    try:
        import core
        for app in core.list_apps(udid):
            if app.get("bundleId") == bundle_id:
                return str(app.get("version") or "").strip(), str(app.get("buildVersion") or app.get("build") or "").strip()
    except (OSError, RuntimeError, ValueError, TypeError, ImportError):
        pass
    return "", ""


def resolve_entry_build(
    entry: dict[str, Any],
    *,
    global_ipa_dir: Path | None = None,
    cache_dir: Path = DEFAULT_BUILDS_DIR,
    udid: str | None = None,
    force_install: bool = False,
) -> BuildArtifact | None:
    """Resolve an optional pre-suite build artifact for ``entry``.

    Priority:
      1. ``entry["ipa"]`` (explicit local ``.ipa`` / ``.app`` / ``.xcarchive``)
      2. ``entry["fetch_cmd"]``
      3. ``entry["pgyer_app_key"]`` / ``entry["pgyer_shortcut"]``
      4. ``entry["ipa_url"]``
      5. ``entry["ipa_dir"]`` or ``global_ipa_dir``
    """
    bundle_id = str(entry.get("bundle_id") or "").strip()
    if not bundle_id:
        return None

    artifact: BuildArtifact | None = None
    if entry.get("ipa"):
        meta = inspect_artifact_metadata(Path(str(entry["ipa"])))
        artifact = BuildArtifact(
            path=meta["install_path"],
            source="explicit",
            bundle_id=meta.get("bundle_id") or bundle_id,
            short_version=meta.get("short_version") or "",
            build_version=meta.get("build_version") or "",
            dsym_path=meta.get("dsym_path"),
        )
    elif entry.get("fetch_cmd"):
        artifact = run_fetch_command(bundle_id, entry["fetch_cmd"], cache_dir=cache_dir)
    elif entry.get("pgyer_app_key") or entry.get("pgyer_shortcut"):
        api_key = str(entry.get("pgyer_api_key") or os.environ.get("PGYER_API_KEY") or "").strip()
        artifact = fetch_pgyer_build(
            bundle_id,
            api_key=api_key,
            app_key=str(entry.get("pgyer_app_key") or "").strip(),
            shortcut=str(entry.get("pgyer_shortcut") or "").strip(),
            cache_dir=cache_dir,
        )
    elif entry.get("ipa_url"):
        auth_header = str(entry.get("auth_header") or os.environ.get("PEREGRINE_BUILD_AUTH_HEADER") or "").strip()
        artifact = fetch_url_build(
            bundle_id,
            str(entry["ipa_url"]).strip(),
            auth_header=auth_header,
            cache_dir=cache_dir,
        )
    else:
        scan_dir = Path(str(entry["ipa_dir"])) if entry.get("ipa_dir") else global_ipa_dir
        if scan_dir is not None:
            artifact = find_latest_local_build(bundle_id, scan_dir)

    if artifact is None:
        return None

    if not force_install and udid and artifact.short_version:
        cur_short, cur_build = device_installed_version(udid, bundle_id)
        if cur_short and cur_short == artifact.short_version:
            if not artifact.build_version or not cur_build or cur_build == artifact.build_version:
                artifact.skipped_same_version = True
    return artifact
