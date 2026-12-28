#!/usr/bin/env python3
"""Unit tests for the 3 optional enhancements:
1. Declarative pre_steps business script compiler & suite wiring
2. Offline VLM semantic UI audit (sampling, OpenAI/Gemini parsing, graceful skip, report/ledger merge)
3. Defect ledger auto-resolve + reopen on regression & cross-version comparison in trend_report
"""
from __future__ import annotations

import json
import os
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest import mock

REPO_ROOT = Path(__file__).resolve().parents[3]
LAUNCH_DIR = REPO_ROOT / "tools" / "launch"
if str(LAUNCH_DIR) not in sys.path:
    sys.path.insert(0, str(LAUNCH_DIR))

import defect_ledger  # noqa: E402
import pre_steps  # noqa: E402
import regression_report  # noqa: E402
import repro_report  # noqa: E402
import suite_runner  # noqa: E402
import trend_report  # noqa: E402
import vlm_audit  # noqa: E402


class TestPreSteps(unittest.TestCase):
    def test_compile_inline_pre_steps_and_suite_command(self):
        spec = [
            {"act": "tap", "text": "Continue"},
            {"act": "wait", "duration": 2},
            {"act": "type", "id": "search_box", "text": "monstera"},
            {"act": "click", "x": 120, "y": 400},
            {"act": "deeplink", "url": "demoplant://identify"},
        ]
        cases = pre_steps.compile_pre_steps_to_runner_cases(spec)
        self.assertEqual(len(cases), 1)
        c = cases[0]
        self.assertEqual(c["timeout"], 0)
        self.assertFalse(c["restart"])
        self.assertEqual([s["act"] for s in c["steps"]], ["CLICK", "WAIT", "TYPE", "CLICK", "SCHEMA"])
        self.assertEqual(c["steps"][3]["pos"], [120, 400, 44, 44])
        self.assertEqual(c["steps"][4]["name"], "demoplant://identify")

        cmd = suite_runner.build_cli_command({"bundle_id": "com.example.plantapp", "duration": 5, "pre_steps": spec})
        self.assertIn("--env", cmd)
        env_arg = cmd[cmd.index("--env") + 1]
        self.assertTrue(env_arg.startswith("PEREGRINE_REPLAY_CASES_JSON="))

    def test_compile_file_spec_and_preserve_existing_cases(self):
        with tempfile.TemporaryDirectory() as td:
            f = Path(td) / "login.json"
            f.write_text(json.dumps({
                "name": "ai_photo_flow",
                "schema": "demoart://scan",
                "steps": [{"act": "click", "id": "album_btn"}],
            }), encoding="utf-8")
            existing = json.dumps([{"name": "existing", "timeout": 0, "restart": False, "steps": [{"act": "WAIT", "duration": 1}]}])
            encoded = pre_steps.encode_runner_cases_env(f, existing_json=existing)
            parsed = json.loads(encoded)
            self.assertEqual(len(parsed), 2)
            self.assertEqual(parsed[0]["name"], "ai_photo_flow")
            self.assertEqual(parsed[0]["schema"], "demoart://scan")
            self.assertEqual(parsed[1]["name"], "existing")


class TestVLMAudit(unittest.TestCase):
    def test_graceful_skip_without_api_key(self):
        with tempfile.TemporaryDirectory() as td:
            with mock.patch.dict(os.environ, {
                "PEREGRINE_VLM_API_KEY": "",
                "GEMINI_API_KEY": "",
                "OPENAI_API_KEY": "",
                "PEREGRINE_VLM_BASE_URL": "",
                "PEREGRINE_VLM_PROVIDER": "",
            }, clear=False):
                res = vlm_audit.audit_round_with_vlm(Path(td), write_json=False)
            self.assertEqual(res["status"], "skipped")
            self.assertEqual(res["total_defects"], 0)

    def test_sample_audit_merge_repro_and_ledger(self):
        with tempfile.TemporaryDirectory() as td:
            rdir = Path(td) / "run-20261224-220000"
            (rdir / "device").mkdir(parents=True)
            zpath = rdir / "device" / "peregrine-shots.zip"
            with zipfile.ZipFile(zpath, "w") as zf:
                zf.writestr("index.json", json.dumps([
                    {"file": "step-0001.jpg", "step": 1, "fingerprint": "fp1", "activity": "Home"},
                    {"file": "step-0002.jpg", "step": 2, "fingerprint": "fp1", "activity": "Home"},
                    {"file": "step-0003.jpg", "step": 3, "fingerprint": "fp2", "activity": "Result"},
                ]))
                for name in ("step-0001.jpg", "step-0002.jpg", "step-0003.jpg"):
                    zf.writestr(name, b"\xff\xd8\xff\xe0fakejpeg")

            frames = vlm_audit.sample_round_frames(rdir, max_frames=10)
            # Duplicate fingerprint fp1 deduplicated -> 2 frames
            self.assertEqual(len(frames), 2)

            fake_oai_resp = {
                "choices": [{
                    "message": {
                        "content": '```json\n{"defects":[{"kind":"text_truncation","severity":"high","detail":"底部提交按钮文字被截断","region":"bottom"}]}\n```'
                    }
                }]
            }
            with mock.patch.object(vlm_audit, "_post_json", return_value=fake_oai_resp):
                res = vlm_audit.audit_round_with_vlm(
                    rdir,
                    max_frames=2,
                    provider="openai",
                    api_key="test-key",
                    base_url="https://vlm.example.test/v1",
                    model="gpt-4o-mini",
                    write_json=True,
                )
            self.assertEqual(res["status"], "ok")
            self.assertEqual(res["total_defects"], 1)  # deduped across 2 frames
            self.assertTrue((rdir / "vlm-ui-defects.json").is_file())

            # Merged into repro_report.load_visual_defects and defect_ledger.extract_round_defects
            repro_defs = repro_report.load_visual_defects(rdir)
            self.assertEqual(len(repro_defs), 1)
            self.assertEqual(repro_defs[0]["kind"], "text_truncation")

            ledger_defs = defect_ledger.extract_round_defects(rdir, bundle_id="com.example.artapp")
            self.assertTrue(any(d["kind"] == "vlm:text_truncation" for d in ledger_defs))

            parsed_row = regression_report.parse_round(rdir)
            self.assertEqual(parsed_row["visual_defects"], 1)
            self.assertEqual(parsed_row["visual_defect_kinds"].get("vlm:text_truncation"), 1)


class TestLedgerAutoResolveAndVersionCompare(unittest.TestCase):
    def test_auto_resolve_after_three_clean_runs_and_reopen_on_regression(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            ledger = root / "defect-ledger.json"
            bid = "com.example.artapp"

            def _mk_round(name: str, has_defect: bool) -> Path:
                d = root / name
                d.mkdir(parents=True)
                if has_defect:
                    (d / "visual-defects.json").write_text(json.dumps({
                        "total_defects": 1,
                        "defects": [{"kind": "blank_screen", "detail": "white screen on result"}],
                    }), encoding="utf-8")
                return d

            r1 = _mk_round("run-20261220-010000", True)
            s1 = defect_ledger.update_ledger([(r1, bid)], ledger, auto_resolve_after=3)
            self.assertEqual(s1["new_count"], 1)
            self.assertEqual(s1["resolved_count"], 0)
            sig = s1["new_defects"][0]["signature"]

            # 2 clean runs -> still open (clean_streak = 2)
            for idx, nm in enumerate(("run-20261221-010000", "run-20261222-010000"), 1):
                res = defect_ledger.update_ledger([(_mk_round(nm, False), bid)], ledger, auto_resolve_after=3)
                self.assertEqual(res["resolved_count"], 0)
                st = json.loads(ledger.read_text(encoding="utf-8"))[sig]
                self.assertEqual(st["status"], "open")
                self.assertEqual(st["clean_streak"], idx)

            # 3rd clean run -> auto-resolved!
            s4 = defect_ledger.update_ledger([(_mk_round("run-20261223-010000", False), bid)], ledger, auto_resolve_after=3)
            self.assertEqual(s4["resolved_count"], 1)
            st = json.loads(ledger.read_text(encoding="utf-8"))[sig]
            self.assertEqual(st["status"], "resolved")
            self.assertEqual(st["resolved_at"], "run-20261223-010000")

            # Defect reappears -> reopened!
            s5 = defect_ledger.update_ledger([(_mk_round("run-20261224-010000", True), bid)], ledger, auto_resolve_after=3)
            self.assertEqual(s5["reopened_count"], 1)
            st = json.loads(ledger.read_text(encoding="utf-8"))[sig]
            self.assertEqual(st["status"], "open")
            self.assertEqual(st["clean_streak"], 0)

    def test_cross_version_comparison_computation_and_html(self):
        apps = [{
            "bundle_id": "com.example.artapp",
            "app_name": "DemoArt",
            "run_count": 3,
            "latest_verdict": "PASS",
            "alerts": [],
            "points": [
                {"run_id": "run-1", "app_version": "1.8.0", "verdict": "PASS", "actions": 200, "actions_per_min": 20.0, "change_rate": 0.40, "median_ms": 16.0, "peak_mb": 150.0, "crashes": 0},
                {"run_id": "run-2", "app_version": "1.8.1", "verdict": "PASS", "actions": 240, "actions_per_min": 24.0, "change_rate": 0.48, "median_ms": 15.0, "peak_mb": 175.0, "crashes": 0},
                {"run_id": "run-3", "app_version": "1.8.1", "verdict": "PASS", "actions": 260, "actions_per_min": 26.0, "change_rate": 0.50, "median_ms": 15.0, "peak_mb": 185.0, "crashes": 0},
            ],
        }]
        comps = trend_report.build_version_comparisons(apps)
        self.assertEqual(len(comps), 1)
        c = comps[0]
        self.assertEqual(c["prev_version"], "1.8.0")
        self.assertEqual(c["curr_version"], "1.8.1")
        self.assertAlmostEqual(c["delta"]["peak_mb"], 30.0)
        self.assertAlmostEqual(c["delta"]["change_rate"], 0.09)

        html_doc = trend_report.render_trends_html({"total_apps": 1, "apps": apps, "version_comparisons": comps})
        self.assertIn("跨版本横评", html_doc)
        self.assertIn("v1.8.0", html_doc)
        self.assertIn("v1.8.1", html_doc)


class TestHttpUtilAndRefactoring(unittest.TestCase):
    def test_http_util_curl_fallback_keeps_secret_headers_out_of_argv(self):
        import ssl
        import subprocess
        import http_util

        seen_cmd: list[str] = []
        seen_header_body: list[str] = []

        def _fake_run(cmd, **kwargs):
            seen_cmd.extend(cmd)
            for idx, arg in enumerate(cmd):
                if arg == "-H" and idx + 1 < len(cmd) and cmd[idx + 1].startswith("@"):
                    hdr_file = Path(cmd[idx + 1][1:])
                    seen_header_body.append(hdr_file.read_text(encoding="utf-8"))
            return subprocess.CompletedProcess(cmd, 0, stdout=b'{"ok":true}', stderr=b"")

        with mock.patch("urllib.request.urlopen", side_effect=ssl.SSLCertVerificationError("certificate verify failed")), \
             mock.patch("subprocess.run", side_effect=_fake_run):
            status, body, used_curl = http_util.post_raw(
                "https://api.example.test/v1/hook",
                b"{}",
                {"Authorization": "Bearer super-secret-tok"},
                timeout=10.0,
            )
        self.assertEqual(status, 200)
        self.assertTrue(used_curl)
        self.assertEqual(json.loads(body), {"ok": True})
        self.assertNotIn("super-secret-tok", " ".join(seen_cmd))
        self.assertTrue(any("Bearer super-secret-tok" in h for h in seen_header_body))

    def test_panels_js_supports_resolved_and_version_comparisons(self):
        src = (LAUNCH_DIR / "web" / "panels.js").read_text(encoding="utf-8")
        self.assertIn("version_comparisons", src)
        self.assertIn("fixed|resolved|ignored|open", src)
        self.assertIn("resolved_at", src)

    def test_regression_report_helpers_tolerate_corrupt_sidecars(self):
        with tempfile.TemporaryDirectory() as td:
            rdir = Path(td)
            (rdir / "visual-defects.json").write_text("{corrupt", encoding="utf-8")
            (rdir / "repro-cases.json").write_text("{corrupt", encoding="utf-8")
            total, kinds = regression_report._load_visual_defect_summary(rdir)
            self.assertEqual(total, 0)
            self.assertEqual(kinds, {})
            leaks, mkind, slope, hitches = regression_report._load_repro_sidecar_metrics(rdir)
            self.assertEqual((leaks, mkind, slope, hitches), (0, "", None, 0))


if __name__ == "__main__":
    unittest.main()
