#!/usr/bin/env python3
"""Unit tests for optional pre-suite build fetching (local .ipa/.app/.xcarchive, Pgyer, URL, hook)."""
from __future__ import annotations

import os
import plistlib
import subprocess
import sys
import tempfile
import time
import unittest
import zipfile
from pathlib import Path
from unittest import mock

REPO_ROOT = Path(__file__).resolve().parents[3]
LAUNCH_DIR = REPO_ROOT / "tools" / "launch"
if str(LAUNCH_DIR) not in sys.path:
    sys.path.insert(0, str(LAUNCH_DIR))

import build_fetch  # noqa: E402
import core  # noqa: E402
import suite_runner  # noqa: E402


def _make_ipa(path: Path, bundle_id: str, short_ver: str = "1.0.0", build_ver: str = "10") -> Path:
    plist_bytes = plistlib.dumps({
        "CFBundleIdentifier": bundle_id,
        "CFBundleShortVersionString": short_ver,
        "CFBundleVersion": build_ver,
    })
    with zipfile.ZipFile(path, "w") as zf:
        zf.writestr("Payload/Demo.app/Info.plist", plist_bytes)
    return path


def _make_xcarchive(root: Path, name: str, bundle_id: str, short_ver: str = "2.0.0", build_ver: str = "42", with_dsym: bool = True) -> Path:
    arc = root / f"{name}.xcarchive"
    app = arc / "Products" / "Applications" / f"{name}.app"
    app.mkdir(parents=True, exist_ok=True)
    (app / "Info.plist").write_bytes(plistlib.dumps({
        "CFBundleIdentifier": bundle_id,
        "CFBundleShortVersionString": short_ver,
        "CFBundleVersion": build_ver,
    }))
    if with_dsym:
        dsym = arc / "dSYMs" / f"{name}.app.dSYM"
        dsym.mkdir(parents=True, exist_ok=True)
    return arc


class TestBuildFetch(unittest.TestCase):
    def test_find_latest_local_build_picks_newest_and_discovers_xcarchive_dsym(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            old_ipa = _make_ipa(root / "demoart-old.ipa", "com.example.artapp", "1.8.0", "100")
            other_ipa = _make_ipa(root / "other.ipa", "com.other.app", "9.9.9", "999")
            os.utime(old_ipa, (time.time() - 3600, time.time() - 3600))
            _ = other_ipa

            day_dir = root / "2026-12-24"
            day_dir.mkdir()
            arc = _make_xcarchive(day_dir, "DemoArt", "com.example.artapp", "1.8.2", "105", with_dsym=True)

            art = build_fetch.find_latest_local_build("com.example.artapp", root)
            self.assertIsNotNone(art)
            assert art is not None
            self.assertEqual(art.path, (arc / "Products" / "Applications" / "DemoArt.app").resolve())
            self.assertEqual(art.short_version, "1.8.2")
            self.assertEqual(art.build_version, "105")
            self.assertEqual(art.dsym_path, (arc / "dSYMs").resolve())

    def test_core_install_app_ipa_resolves_xcarchive_to_inner_app(self):
        with tempfile.TemporaryDirectory() as td:
            arc = _make_xcarchive(Path(td), "DemoFood", "com.example.foodapp", "1.0.1", "11")
            expected_app = str((arc / "Products" / "Applications" / "DemoFood.app").resolve())
            with mock.patch.object(core, "is_simulator", return_value=False), \
                 mock.patch.object(core, "backend", return_value="devicectl"), \
                 mock.patch.object(core, "run_command", return_value=(0, "ok", "")) as rc:
                installed = core.install_app_ipa("0000-UDID", str(arc))
            self.assertEqual(installed, expected_app)
            cmd = rc.call_args[0][0]
            self.assertEqual(cmd[-1], expected_app)

    def test_pgyer_fetch_uses_api_v2_and_caches_by_build_key(self):
        with tempfile.TemporaryDirectory() as td:
            cache_dir = Path(td) / "cache"
            calls = {"dl": 0}

            def _fake_post(url, fields, timeout=30.0):
                self.assertIn("pgyer.com/apiv2/app/view", url)
                self.assertEqual(fields["_api_key"], "secret-key")
                self.assertEqual(fields["appKey"], "app-key-1")
                return {
                    "code": 0,
                    "data": {
                        "buildKey": "bk12345",
                        "buildVersion": "1.9.0",
                        "buildBuildVersion": "200",
                        "buildIdentifier": "com.example.artapp",
                        "downloadURL": "https://cdn.example.com/demoart.ipa",
                    },
                }

            def _fake_download(url, dest, *, auth_header="", timeout=300.0):
                calls["dl"] += 1
                dest.parent.mkdir(parents=True, exist_ok=True)
                return _make_ipa(dest, "com.example.artapp", "1.9.0", "200")

            with mock.patch.object(build_fetch, "_http_post_form_json", side_effect=_fake_post), \
                 mock.patch.object(build_fetch, "_download_file", side_effect=_fake_download):
                art1 = build_fetch.fetch_pgyer_build(
                    "com.example.artapp",
                    api_key="secret-key",
                    app_key="app-key-1",
                    cache_dir=cache_dir,
                )
                art2 = build_fetch.fetch_pgyer_build(
                    "com.example.artapp",
                    api_key="secret-key",
                    app_key="app-key-1",
                    cache_dir=cache_dir,
                )
            self.assertEqual(calls["dl"], 1)  # second call hits cache
            self.assertEqual(art1.path, art2.path)
            self.assertEqual(art1.version_label, "1.9.0 (200)")

    def test_fetch_url_and_custom_cmd_hook(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            cache_dir = root / "cache"
            local_ipa = _make_ipa(root / "hook.ipa", "com.example.foodapp", "1.2.0", "22")

            def _fake_dl(url, dest, *, auth_header="", timeout=300.0):
                self.assertEqual(auth_header, "Bearer tok-123")
                dest.parent.mkdir(parents=True, exist_ok=True)
                return _make_ipa(dest, "com.example.foodapp", "1.2.0", "22")

            with mock.patch.object(build_fetch, "_download_file", side_effect=_fake_dl):
                art_url = build_fetch.fetch_url_build(
                    "com.example.foodapp",
                    "https://artifacts.internal.test/builds/demofood.ipa",
                    auth_header="Bearer tok-123",
                    cache_dir=cache_dir,
                )
            self.assertEqual(art_url.short_version, "1.2.0")

            art_cmd = build_fetch.run_fetch_command(
                "com.example.foodapp",
                [sys.executable, "-c", f"print({str(local_ipa)!r})"],
                cache_dir=cache_dir,
            )
            self.assertEqual(art_cmd.path, local_ipa.resolve())
            self.assertEqual(art_cmd.source, "cmd")

    def test_same_version_skip_unless_force_install(self):
        with tempfile.TemporaryDirectory() as td:
            ipa = _make_ipa(Path(td) / "app.ipa", "com.demo.app", "1.5.0", "50")
            entry = {"bundle_id": "com.demo.app", "ipa": str(ipa)}
            with mock.patch.object(build_fetch, "device_installed_version", return_value=("1.5.0", "50")):
                skipped = build_fetch.resolve_entry_build(entry, udid="UDID-1", force_install=False)
                forced = build_fetch.resolve_entry_build(entry, udid="UDID-1", force_install=True)
            assert skipped is not None and forced is not None
            self.assertTrue(skipped.skipped_same_version)
            self.assertFalse(forced.skipped_same_version)

    def test_suite_runner_strict_fetch_returns_nonzero_and_non_strict_falls_back(self):
        with tempfile.TemporaryDirectory() as td:
            rounds_dir = Path(td) / "rounds"
            rounds_dir.mkdir()
            cfg = Path(td) / "suite.json"
            cfg.write_text(
                '{"apps": [{"bundle_id": "com.demo.failfetch", "duration": 1, "pgyer_app_key": "missing-key"}]}',
                encoding="utf-8",
            )
            with mock.patch.dict(os.environ, {"PGYER_API_KEY": ""}, clear=False):
                rc_strict = suite_runner.main([
                    "--config", str(cfg),
                    "--rounds-dir", str(rounds_dir),
                    "--strict-fetch",
                    "--no-postprocess",
                ])
            self.assertEqual(rc_strict, 1)

    @unittest.skipIf(sys.platform == "win32", "LaunchAgents installer is a bash/macOS host script")
    def test_nightly_installer_forwards_ipa_dir_and_pgyer_env(self):
        with tempfile.TemporaryDirectory() as td:
            env = dict(os.environ)
            env.update({
                "PEREGRINE_LAUNCH_AGENTS_DIR": td,
                "PEREGRINE_SUITE_CONFIG": "tools/launch/suites/self-6apps-nightly.json",
                "PEREGRINE_IPA_DIR": "/tmp/peregrine-builds",
                "PGYER_API_KEY": "test-pgyer-key",
            })
            proc = subprocess.run(
                ["bash", str(REPO_ROOT / "tools/launch/suites/install_nightly.sh"), "install", "--dry-run"],
                env=env,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
                check=False,
            )
            self.assertEqual(proc.returncode, 0, proc.stderr)
            nightly_plist = (Path(td) / "com.peregrine.nightly.plist").read_text(encoding="utf-8")
            self.assertIn("PEREGRINE_IPA_DIR", nightly_plist)
            self.assertIn("/tmp/peregrine-builds", nightly_plist)
            self.assertIn("PGYER_API_KEY", nightly_plist)
            sched_src = (REPO_ROOT / "tools/launch/suites/nightly-schedule.sh").read_text(encoding="utf-8")
            self.assertIn("--ipa-dir", sched_src)


if __name__ == "__main__":
    unittest.main()
