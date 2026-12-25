"""Peregrine static audit scanner: repo root, project rules, and host checks."""
from __future__ import annotations

import importlib.util
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]
SCRIPT = REPO / "tools" / "scripts" / "static_audit.py"


def load_audit():
    spec = importlib.util.spec_from_file_location("peregrine_static_audit", SCRIPT)
    module = importlib.util.module_from_spec(spec)
    assert spec.loader is not None
    spec.loader.exec_module(module)
    return module


class TestStaticAudit(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.audit = load_audit()

    def test_default_root_is_repository(self):
        self.assertEqual(self.audit.DEFAULT_ROOT, REPO)
        self.assertTrue((self.audit.DEFAULT_ROOT / "Peregrine").is_dir())
        self.assertTrue((self.audit.DEFAULT_ROOT / "tools" / "launch" / "server.py").is_file())

    def test_current_tree_has_no_strict_violations(self):
        findings, counts = self.audit.collect_findings(REPO, include_tests=False)
        strict = []
        for cat in self.audit._STRICT_FAIL_CATEGORIES:
            strict.extend(findings.get(cat, []))
        self.assertGreater(counts["python"], 0)
        self.assertGreater(counts["objc"], 0)
        self.assertEqual(strict, [])

    def test_forbidden_import_and_behavior_uikit_are_reported(self):
        with tempfile.TemporaryDirectory() as raw:
            root = Path(raw)
            runner = root / "Peregrine" / "peregrine-runner" / "run"
            behavior = root / "Peregrine" / "peregrine-behavior" / "session"
            runner.mkdir(parents=True)
            behavior.mkdir(parents=True)
            (runner / "PGDemo.m").write_text('#import <GCDWebServer/GCDWebServer.h>\n', encoding="utf-8")
            (behavior / "PGSession.m").write_text("#import <UIKit/UIKit.h>\n", encoding="utf-8")
            forbidden = self.audit.scan_forbidden_deps(root)
            uikit = self.audit.scan_behavior_uikit(root)
            self.assertTrue(any("GCDWebServer" in item[2] for item in forbidden))
            self.assertTrue(any("UIKit" in item[2] for item in uikit))

    def test_host_unix_call_without_windows_branch_is_reported(self):
        with tempfile.TemporaryDirectory() as raw:
            root = Path(raw)
            launch = root / "tools" / "launch"
            launch.mkdir(parents=True)
            (launch / "server.py").write_text("import os\nos.killpg(1, 15)\n", encoding="utf-8")
            findings = self.audit.scan_host_unix(root)
            self.assertEqual(len(findings), 1)
            self.assertIn("server.py:2", findings[0][2])


if __name__ == "__main__":
    unittest.main()
