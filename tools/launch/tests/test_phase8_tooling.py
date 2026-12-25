"""Offline unit tests for Phase 8 end-to-end telemetry, dSYM clustering, CLI subcommands, and Web UI."""
from __future__ import annotations

import json
import sys
import tempfile
import unittest
from pathlib import Path

LAUNCH_DIR = Path(__file__).resolve().parents[1]
if str(LAUNCH_DIR) not in sys.path:
    sys.path.insert(0, str(LAUNCH_DIR))

import cli  # noqa: E402
import core  # noqa: E402
import defect_ledger  # noqa: E402
import issue_draft  # noqa: E402
import regression_report  # noqa: E402
import repro_report  # noqa: E402
import suite_runner  # noqa: E402


class TestPhase8Tooling(unittest.TestCase):
    def test_stub_net_errors_end_to_end_and_defect_correlation(self):
        with tempfile.TemporaryDirectory() as td:
            rd = Path(td) / "run-20261220-160000"
            (rd / "device").mkdir(parents=True)
            events = [
                {"event_type": "task_start", "bundle_id": "com.demo.net", "uptime": 1.0},
                {
                    "event_type": "stub_net_errors",
                    "count": 3,
                    "errors": [
                        {"url_path": "https://api.demo.com/v1/feed", "status": 502, "error_code": 0, "duration_ms": 420.0, "ts": 10},
                        {"url_path": "https://api.demo.com/v1/profile", "status": 404, "error_code": 0, "duration_ms": 110.0, "ts": 11},
                        {"url_path": "https://api.demo.com/v1/slow", "status": 200, "error_code": 0, "duration_ms": 3850.0, "ts": 12},
                    ],
                },
                {"event_type": "task_end", "end_reason": "duration", "uptime": 61.0},
            ]
            (rd / "device" / "peregrine-events.jsonl").write_text(
                "\n".join(json.dumps(e) for e in events) + "\n", encoding="utf-8"
            )
            (rd / "visual-defects.json").write_text(
                json.dumps({"defects": [{"kind": "blank_screen", "step": 5, "detail": "white screen detected"}]}),
                encoding="utf-8",
            )
            parsed = regression_report.parse_round(rd)
            self.assertEqual(parsed["net_error_count"], 3)
            self.assertEqual(parsed["net_5xx_count"], 1)

            net = repro_report.load_net_errors(rd)
            self.assertEqual(net["total"], 3)
            self.assertEqual(net["http_5xx"], 1)
            self.assertEqual(net["http_4xx"], 1)
            self.assertEqual(net["slow_3s"], 1)
            self.assertEqual(net["top"][0]["status"], 502)

            out = repro_report.generate_repro_report(rd)
            html_txt = Path(out["html_path"]).read_text(encoding="utf-8")
            self.assertIn("Stub 脱敏网络异常 Top-10", html_txt)
            self.assertIn("api.demo.com/v1/feed", html_txt)
            cases = json.loads(Path(out["cases_path"]).read_text(encoding="utf-8"))
            self.assertEqual(cases["net_errors"]["http_5xx"], 1)
            # Defect correlated with 502 backend error
            self.assertTrue(any("同轮捕获后端异常" in str(i.get("detail", "")) for i in cases["incidents"]))

            draft = issue_draft.build_issue_draft(rd, repro_data=cases)
            self.assertIn("Stub 脱敏网络异常", draft["body"])
            self.assertIn("HTTP 502", draft["body"])

        cmd = suite_runner.build_cli_command({"bundle_id": "com.demo.net", "net_watch": True, "dsym": "/tmp/App.dSYM"})
        self.assertIn("--net-watch", cmd)
        self.assertIn("--dsym", cmd)

    def test_dsym_forwarding_stack_clustering_and_reopen_lifecycle(self):
        cmd = core.collect_command("udid-1", "com.demo.app", "1.0", "/tmp/l", "/tmp/c", dsym_path="/tmp/App.dSYM")
        self.assertIn("--dsym", cmd)
        self.assertIn("/tmp/App.dSYM", cmd)

        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            ledger = root / "defect-ledger.json"

            def _mk_crash_round(name: str, addr: str) -> Path:
                rd = root / name
                (rd / "crash").mkdir(parents=True)
                (rd / "crash" / "crash-summary.json").write_text(
                    json.dumps({
                        "crashes": 1,
                        "jetsam": 0,
                        "groups": [{
                            "exception": "EXC_BAD_ACCESS",
                            "top_frames": [
                                f"DemoApp {addr} -[FeedVC reloadData] (FeedVC.m:42)",
                                "UIKitCore 0x1002 -[UITableView layoutSubviews]",
                            ],
                        }],
                    }),
                    encoding="utf-8",
                )
                return rd

            r1 = _mk_crash_round("run-20261220-160001", "0x104001a0")
            r2 = _mk_crash_round("run-20261220-160002", "0x104999ff")
            r3 = _mk_crash_round("run-20261220-160003", "0x104888aa")

            # Hex address volatility should normalize to the exact same fingerprint
            d1 = defect_ledger.extract_round_defects(r1, "com.demo.app")
            d2 = defect_ledger.extract_round_defects(r2, "com.demo.app")
            self.assertEqual(len(d1), 1)
            self.assertEqual(d1[0]["signature"], d2[0]["signature"])
            sig = d1[0]["signature"]

            res1 = defect_ledger.update_ledger([(r1, "com.demo.app")], ledger, write=True)
            self.assertEqual(res1["new_count"], 1)
            self.assertEqual(res1["reopened_count"], 0)

            updated = defect_ledger.set_defect_status(ledger, sig, "fixed")
            self.assertEqual(updated["status"], "fixed")

            # Reappearance after marked fixed -> reopened regression!
            res3 = defect_ledger.update_ledger([(r3, "com.demo.app")], ledger, write=True)
            self.assertEqual(res3["reopened_count"], 1)
            self.assertEqual(res3["reopened_defects"][0]["status"], "open")
            self.assertEqual(res3["reopened_defects"][0]["reopened_at"], "run-20261220-160003")

    def test_unified_cli_subcommands_parser_and_ledger_handler(self):
        parser = cli.build_parser()
        a_diff = parser.parse_args(["diff", "run-a", "run-b", "--threshold", "3.5"])
        self.assertEqual(a_diff.command, "diff")
        self.assertEqual(a_diff.threshold, 3.5)

        a_trend = parser.parse_args(["trend", "--limit", "10", "--json"])
        self.assertEqual(a_trend.command, "trend")
        self.assertEqual(a_trend.limit, 10)

        a_rep = parser.parse_args(["report", "run-a", "--window", "8"])
        self.assertEqual(a_rep.command, "report")
        self.assertEqual(a_rep.window, 8)

        with tempfile.TemporaryDirectory() as td:
            lp = Path(td) / "defect-ledger.json"
            lp.write_text(json.dumps({
                "abc123456789": {
                    "signature": "abc123456789",
                    "bundle_id": "com.demo.app",
                    "kind": "crash",
                    "title": "EXC_BAD_ACCESS",
                    "status": "open",
                    "seen_count": 2,
                    "last_seen": "run-1",
                }
            }), encoding="utf-8")
            a_set = parser.parse_args(["ledger", "--ledger-path", str(lp), "--set-status", "abc123456789", "ignored"])
            self.assertEqual(cli.cmd_ledger(a_set), 0)
            saved = json.loads(lp.read_text(encoding="utf-8"))
            self.assertEqual(saved["abc123456789"]["status"], "ignored")

    def test_feishu_webhook_reopened_net_fps_and_paywall_canvas_guard(self):
        payload = suite_runner.build_webhook_payload(
            "https://open.feishu.cn/open-apis/bot/v2/hook/example-token",
            rows=[{
                "run_id": "run-1",
                "bundle_id": "com.demo.game",
                "verdict": "WARN",
                "actions": 120,
                "median_ms": 16.0,
                "peak_mb": 420.0,
                "net_5xx_count": 2,
                "fps_p10": 28.5,
                "reasons": [],
            }],
            defect_summary={
                "new_count": 0,
                "known_count": 1,
                "reopened_count": 1,
                "new_defects": [],
                "reopened_defects": [{
                    "bundle_id": "com.demo.game",
                    "kind": "crash",
                    "title": "EXC_BAD_ACCESS @ -[FeedVC reloadData]",
                }],
            },
        )
        self.assertEqual(payload["msg_type"], "interactive")
        self.assertEqual(payload["card"]["header"]["template"], "red")
        text = json.dumps(payload["card"]["elements"], ensure_ascii=False)
        self.assertIn("🔁 回归 **1**", text)
        self.assertIn("EXC_BAD_ACCESS", text)
        self.assertIn("net_5xx=2", text)
        self.assertIn("fps_p10=28.5", text)

        gate_src = (LAUNCH_DIR.parents[1] / "Peregrine" / "peregrine-runner" / "gate" / "PGOverlayGate.m").read_text(encoding="utf-8")
        self.assertIn("PGOverlayPixelFallbackHasReadableCanvas", gate_src)
        fb_src = (LAUNCH_DIR.parents[1] / "Peregrine" / "peregrine-runner" / "run" / "PGExplorationFeedback.m").read_text(encoding="utf-8")
        self.assertIn("canvasStagnationEscapeForOperate", fb_src)
        self.assertIn("canvas_stagnation_escape", fb_src)

    def test_real_device_regression_fixes_trend_ledger_bundle_and_ssl_fallback(self):
        from unittest import mock
        import urllib.error

        # 1. task_start.result bundle_id fallback
        with tempfile.TemporaryDirectory() as td:
            rounds_dir = Path(td)
            rd = rounds_dir / "run-20261220-193316"
            (rd / "device").mkdir(parents=True)
            (rd / "device" / "peregrine-events.jsonl").write_text(
                json.dumps({"event_type": "task_start", "result": "com.dragon.read", "uptime": 1.0}) + "\n"
                + json.dumps({"event_type": "task_end", "end_reason": "duration", "uptime": 61.0}) + "\n",
                encoding="utf-8",
            )
            parsed = regression_report.parse_round(rd)
            self.assertEqual(parsed["bundle_id"], "com.dragon.read")

            # 2. cli.py trend executes cleanly against real trend_report.build_trends / render_trends_html
            parser = cli.build_parser()
            self.assertEqual(parser.parse_args(["trend"]).rounds_dir, core.ROUNDS_DIR)
            out_html = rounds_dir / "t.html"
            args = parser.parse_args(["trend", "--rounds-dir", str(rounds_dir), "--out", str(out_html)])
            self.assertEqual(cli.cmd_trend(args), 0)
            self.assertTrue(out_html.is_file())
            self.assertIn("com.dragon.read", out_html.read_text(encoding="utf-8"))

        # 3. post_webhook falls back to system curl on CERTIFICATE_VERIFY_FAILED
        fake_proc = mock.Mock(returncode=0, stdout=b'{"StatusCode":0}', stderr=b"")
        with mock.patch("urllib.request.urlopen", side_effect=urllib.error.URLError("CERTIFICATE_VERIFY_FAILED")), \
             mock.patch("subprocess.run", return_value=fake_proc) as m_run:
            ok, info = suite_runner.post_webhook("https://open.feishu.cn/open-apis/bot/v2/hook/test", {"msg_type": "text"})
            self.assertTrue(ok)
            self.assertIn("curl", info)
            self.assertEqual(m_run.call_args[0][0][0], "curl")


if __name__ == "__main__":
    unittest.main()
