"""Offline unit tests for Phase 11 GitLab auto-issue dedup sync and Mac patrol station installer."""
from __future__ import annotations

import json
import os
import plistlib
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

LAUNCH_DIR = Path(__file__).resolve().parents[1]
if str(LAUNCH_DIR) not in sys.path:
    sys.path.insert(0, str(LAUNCH_DIR))

import issue_draft  # noqa: E402
import suite_runner  # noqa: E402


class TestPhase11Tooling(unittest.TestCase):
    def test_gitlab_sync_creates_then_dedup_comments_and_links_in_feishu_card(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            rd = root / "run-20261220-235000"
            (rd / "device").mkdir(parents=True)
            (rd / "device" / "peregrine-events.jsonl").write_text(
                json.dumps({"event_type": "task_start", "result": "com.demo.app", "uptime": 1.0}) + "\n",
                encoding="utf-8",
            )
            ledger_path = root / "defect-ledger.json"
            defect = {
                "signature": "sig123456789",
                "bundle_id": "com.demo.app",
                "kind": "crash",
                "title": "EXC_BAD_ACCESS @ -[HomeVC viewDidLoad]",
                "status": "open",
                "seen_count": 1,
                "last_seen": rd.name,
            }
            ledger_path.write_text(json.dumps({defect["signature"]: defect}), encoding="utf-8")

            # 1. First sync -> creates new GitLab issue and records iid/url in ledger
            with mock.patch.object(
                issue_draft,
                "_gitlab_api_post",
                return_value=(True, {"iid": 42, "web_url": "https://gitlab.example.com/qa/app/-/issues/42"}),
            ) as m_post:
                res1 = issue_draft.sync_defect_to_gitlab(
                    rd,
                    defect,
                    ledger_path,
                    gitlab_url="https://gitlab.example.com",
                    project_id="qa/app",
                    token="tok-secret",
                )
            self.assertTrue(res1["ok"])
            self.assertEqual(res1["action"], "created")
            self.assertEqual(res1["iid"], 42)
            self.assertIn("/issues", m_post.call_args[0][0])

            saved = json.loads(ledger_path.read_text(encoding="utf-8"))
            self.assertEqual(saved["sig123456789"]["gitlab_issue_iid"], 42)
            self.assertEqual(saved["sig123456789"]["gitlab_issue_url"], "https://gitlab.example.com/qa/app/-/issues/42")

            # 2. Second sync for same signature -> appends recurrence note instead of creating duplicate!
            defect["seen_count"] = 2
            with mock.patch.object(
                issue_draft,
                "_gitlab_api_post",
                return_value=(True, {"id": 999}),
            ) as m_note:
                res2 = issue_draft.sync_defect_to_gitlab(
                    rd,
                    defect,
                    ledger_path,
                    gitlab_url="https://gitlab.example.com",
                    project_id="qa/app",
                    token="tok-secret",
                )
            self.assertTrue(res2["ok"])
            self.assertEqual(res2["action"], "commented")
            self.assertIn("/issues/42/notes", m_note.call_args[0][0])

            # 3. Feishu card renders clickable [#42](url) link
            defect["gitlab_issue_iid"] = 42
            defect["gitlab_issue_url"] = "https://gitlab.example.com/qa/app/-/issues/42"
            card = suite_runner.build_feishu_card_payload(
                [{"run_id": rd.name, "bundle_id": "com.demo.app", "verdict": "FAIL", "actions": 10, "crashes": 1}],
                defect_summary={"new_count": 1, "known_count": 0, "new_defects": [defect]},
            )
            blob = json.dumps(card, ensure_ascii=False)
            self.assertIn("[#42](https://gitlab.example.com/qa/app/-/issues/42)", blob)

    @unittest.skipIf(sys.platform == "win32", "LaunchAgents installer is a bash/macOS host script")
    def test_install_nightly_script_syntax_and_dry_run_plists(self):
        script = LAUNCH_DIR / "suites" / "install_nightly.sh"
        self.assertTrue(script.is_file())
        syntax = subprocess.run(["bash", "-n", str(script)], capture_output=True, text=True, check=False)
        self.assertEqual(syntax.returncode, 0, syntax.stderr)

        with tempfile.TemporaryDirectory() as td:
            agents_dir = Path(td) / "LaunchAgents"
            logs_dir = Path(td) / "logs"
            env = dict(os.environ)
            env.update({
                "PEREGRINE_LAUNCH_AGENTS_DIR": str(agents_dir),
                "PEREGRINE_AGENT_LOG_DIR": str(logs_dir),
                "PEREGRINE_WEB_PORT": "18080",
                "PEREGRINE_NIGHTLY_HOUR": "3",
                "PEREGRINE_NIGHTLY_MINUTE": "30",
                "PEREGRINE_SUITE_WEBHOOK": "https://open.feishu.cn/open-apis/bot/v2/hook/demo",
                "PEREGRINE_GITLAB_AUTO_SYNC": "1",
                "GITLAB_PROJECT_ID": "qa/demo",
            })
            proc = subprocess.run(
                ["bash", str(script), "install", "--dry-run"],
                env=env,
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(proc.returncode, 0, proc.stderr + proc.stdout)
            web_plist = plistlib.loads((agents_dir / "com.peregrine.webui.plist").read_bytes())
            nightly_plist = plistlib.loads((agents_dir / "com.peregrine.nightly.plist").read_bytes())
            self.assertEqual(web_plist["Label"], "com.peregrine.webui")
            self.assertIn("18080", web_plist["ProgramArguments"])
            self.assertEqual(nightly_plist["StartCalendarInterval"], {"Hour": 3, "Minute": 30})
            self.assertEqual(nightly_plist["EnvironmentVariables"]["GITLAB_PROJECT_ID"], "qa/demo")

    def test_lifecycle_stress_forwarding_and_event_parsing(self):
        import cli
        import regression_report

        cmd = suite_runner.build_cli_command({"bundle_id": "com.demo.game", "lifecycle_stress": 90})
        self.assertIn("--lifecycle-stress", cmd)
        self.assertIn("90", cmd)

        parser = cli.build_parser()
        args = parser.parse_args(["run", "--bundle-id", "com.demo.game", "--lifecycle-stress", "75"])
        self.assertEqual(args.lifecycle_stress, "75")

        with tempfile.TemporaryDirectory() as td:
            rd = Path(td) / "run-20261221-205000"
            (rd / "device").mkdir(parents=True)
            (rd / "device" / "peregrine-events.jsonl").write_text(
                json.dumps({"event_type": "task_start", "result": "com.demo.game", "uptime": 1.0}) + "\n"
                + json.dumps({"event_type": "lifecycle_stress", "phase": "foreground_return", "returned_foreground": True, "uptime": 95.0}) + "\n"
                + json.dumps({"event_type": "lifecycle_stress", "phase": "foreground_return", "returned_foreground": True, "uptime": 190.0}) + "\n"
                + json.dumps({"event_type": "task_end", "end_reason": "duration", "uptime": 301.0}) + "\n",
                encoding="utf-8",
            )
            parsed = regression_report.parse_round(rd)
            self.assertEqual(parsed["lifecycle_stress_pulses"], 2)

        run_src = (LAUNCH_DIR.parents[1] / "Peregrine" / "peregrine-runner" / "run" / "PGTestRun.m").read_text(encoding="utf-8")
        self.assertIn("PEREGRINE_LIFECYCLE_STRESS_INTERVAL", run_src)
        self.assertIn("performLifecycleStressPulseWithApplication", run_src)

    def test_suspected_leaks_in_parse_round_and_feishu_card(self):
        import regression_report

        with tempfile.TemporaryDirectory() as td:
            rd = Path(td) / "run-20261222-080000"
            (rd / "device").mkdir(parents=True)
            (rd / "device" / "peregrine-events.jsonl").write_text(
                json.dumps({"event_type": "task_start", "result": "com.dragon.read", "uptime": 1.0}) + "\n"
                + json.dumps({"event_type": "task_end", "end_reason": "duration", "uptime": 61.0}) + "\n",
                encoding="utf-8",
            )
            (rd / "repro-cases.json").write_text(
                json.dumps({"memory_leaks": [{"activity": "Page:A", "net_growth_mb": 120.0}, {"activity": "Page:B", "net_growth_mb": 60.0}]}),
                encoding="utf-8",
            )
            parsed = regression_report.parse_round(rd)
            self.assertEqual(parsed["suspected_leaks"], 2)
            card = suite_runner.build_feishu_card_payload([parsed])
            self.assertIn("疑似内存泄漏=2页", json.dumps(card, ensure_ascii=False))


if __name__ == "__main__":
    unittest.main()
