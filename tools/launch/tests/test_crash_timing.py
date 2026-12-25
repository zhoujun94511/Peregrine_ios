"""Exercise runner-log parsing and both crash reports without device access."""
import importlib.util
import json
import pathlib
import tempfile
import unittest
from datetime import datetime, timezone


ROOT = pathlib.Path(__file__).resolve().parents[3]
SPEC = importlib.util.spec_from_file_location("crash_collect", ROOT / "tools/crash/collect.py")
collect = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(collect)

MOMENT = datetime(2026, 10, 31, 2, tzinfo=timezone.utc)


def head(**fields):
    return {"kind": "action_timeout", "time": "2026-10-31T02:00:00Z", **fields}


def timed_head():
    return head(
        action={"type": "tap", "target": "Continue | next\nscreen", "duration_ms": 21200.5},
        result="success",
        app_state=4,
        timeout_ms=15000,
        timing={
            "phases_ms": {"resolve_target": 600.25, "perform_action": 20000, "post_action_state": 100.25},
            "slowest_phase": "perform_action",
        },
    )


def log_line(payload, step=False):
    marker = "peregrine anomaly step" if step else "peregrine anomaly"
    return "2026-10-31 02:00:00 Runner[1:2] %s %s" % (marker, json.dumps(payload, ensure_ascii=False))


class CrashTimingTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory(prefix="peregrine-crash-timing-test-")
        self.addCleanup(directory.cleanup)
        self.directory = pathlib.Path(directory.name)

    def parse(self, lines):
        log = self.directory / "runner.log"
        log.write_text("\n".join(lines) + "\n", encoding="utf-8")
        return collect.read_runner_log(log)

    def report(self, lines):
        anomalies, summary = self.parse(lines)
        unmatched = collect.match_steps([], anomalies)
        timeouts = [item for item in anomalies if item.get("kind") == "action_timeout"]
        out = self.directory / "output"
        data = collect.write_report(
            out, "example.test", MOMENT, MOMENT, [], collect.group([]), unmatched, summary, timeouts,
            {"name": "Test phone", "model": "Test model", "system": "Test OS", "udid": "test-device"},
            {"name": "Test app", "bundle_id": "example.test", "version": "1.0", "build": "1"},
        )
        saved = json.loads((out / "crash-report.json").read_text(encoding="utf-8"))
        markdown = (out / "crash-report.md").read_text(encoding="utf-8")
        return data, saved, markdown

    def test_parser_preserves_diagnostics_and_associates_steps_with_each_head(self):
        first = timed_head()
        second = head(time="2026-10-31T02:01:00Z")
        step = {"time": "2026-10-31T01:59:59Z", "activity": "Home", "act": "tap", "target": "Continue"}
        anomalies, summary = self.parse([
            "unrelated runner output",
            'peregrine anomaly {"invalid json"}',
            log_line(first),
            'peregrine anomaly step {"invalid json"}',
            log_line(step, step=True),
            log_line(second),
            "peregrine anomaly summary action_timeout 2 suspected_crash 0",
        ])
        self.assertEqual(len(anomalies), 2)
        self.assertEqual(anomalies[0]["moment"], MOMENT)
        self.assertEqual(anomalies[0]["steps"], [step])
        self.assertEqual(anomalies[1]["steps"], [])
        for key in ("action", "result", "app_state", "timeout_ms", "timing"):
            self.assertEqual(anomalies[0][key], first[key])
            self.assertNotIn(key, anomalies[1])
        self.assertEqual(summary, {"action_timeout": 2, "suspected_crash": 0})

    def test_json_retains_each_timeouts_diagnostics_and_optional_failure_phase(self):
        first = timed_head()
        second = head(
            time="2026-10-31T02:01:00Z",
            action={"type": "swipe", "target": "Feed", "duration_ms": 16000},
            result="execution_failed", app_state="background", timeout_ms=10000,
            timing={"phases_ms": {"perform_action": 16000}, "slowest_phase": "perform_action",
                    "failure_phase": "perform_action"},
        )
        step = {"time": first["time"], "activity": "Home", "act": "tap", "target": "Continue"}
        data, saved, markdown = self.report([
            log_line(first), log_line(step, step=True),
            log_line(head(kind="suspected_crash")), log_line(second),
            "peregrine anomaly summary action_timeout 2 suspected_crash 1",
        ])
        self.assertEqual(saved, data)
        self.assertEqual(len(saved["timeouts"]), 2)
        for record, original in zip(saved["timeouts"], (first, second)):
            for key in ("action", "result", "app_state", "timeout_ms", "timing"):
                self.assertEqual(record[key], original[key])
            self.assertNotIn("moment", record)
        self.assertEqual(saved["timeouts"][0]["steps"], [step])
        self.assertEqual(saved["timeouts"][1]["steps"], [])
        self.assertNotIn("failure_phase", saved["timeouts"][0]["timing"])
        self.assertEqual(len(saved["exits_without_report"]), 1)
        self.assertEqual(saved["runner"]["action_timeout"], 2)
        self.assertIn("| 失败观测阶段（日志记录） | perform_action |", markdown)
        self.assertIn("| 动作超时 | 2 |", markdown)

    def test_markdown_shows_logged_budget_actual_duration_and_observed_phases(self):
        event = timed_head()
        event["timing"]["diagnostic_overhead_ms"] = 12.5
        _, saved, markdown = self.report([log_line(event)])
        for row in (
            "| 超预算阈值 | 15000 ms |",
            "| 实际动作耗时 | 21200.5 ms |",
            "| 最慢观测阶段 | perform_action |",
            "| resolve_target | 600.25 ms |",
            "| perform_action | 20000 ms |",
            "| post_action_state | 100.25 ms |",
            "| 动作 | tap |",
            "| 目标 | Continue \\| next screen |",
            "| 结果（日志记录） | success |",
            "| App 状态（日志记录） | 4 |",
            "| 诊断记录开销（不计入动作预算） | 12.5 ms |",
        ):
            self.assertIn(row, markdown)
        self.assertIn("观测阶段耗时", markdown)
        self.assertIn("超预算本身不能证明 App 卡死", markdown)
        self.assertIn("不能据此推断 quiescence 等待", markdown)
        self.assertNotIn("失败观测阶段", markdown)
        self.assertEqual(saved["crash_count"], 0)
        self.assertEqual(saved["jetsam_count"], 0)

    def test_old_logs_keep_time_and_steps_without_inventing_diagnostics(self):
        legacy = head()
        step = {"time": legacy["time"], "activity": "Home", "act": "tap", "target": "A|B"}
        data, saved, markdown = self.report([
            log_line(legacy), log_line(step, step=True), log_line(head(time="2026-10-31T02:01:00Z")),
            "peregrine anomaly summary action_timeout 2",
        ])
        self.assertEqual(saved, data)
        self.assertEqual(saved["timeouts"][0], {"time": collect.local_text(MOMENT), "steps": [step]})
        self.assertEqual(set(saved["timeouts"][1]), {"time", "steps"})
        self.assertEqual(saved["timeouts"][1]["steps"], [])
        self.assertIn("| 超预算阈值 | 未记录 |", markdown)
        self.assertIn("| 实际动作耗时 | 未记录 |", markdown)
        self.assertIn("| 最慢观测阶段 | 未记录 |", markdown)
        self.assertIn("各观测阶段耗时：未记录。", markdown)
        self.assertIn("Home | tap | A\\|B", markdown)

    def test_malformed_optional_containers_are_preserved_but_render_safely(self):
        for malformed in (None, False, 7, "invalid", [], ["invalid"]):
            with self.subTest(value=malformed):
                entry = head(action=malformed, timing=malformed, timeout_ms=malformed,
                             result={"unexpected": "object"}, app_state=[4])
                data, saved, markdown = self.report([log_line(entry)])
                self.assertEqual(saved, data)
                for key in ("action", "timing", "timeout_ms", "result", "app_state"):
                    self.assertEqual(saved["timeouts"][0][key], entry[key])
                self.assertIn("| 实际动作耗时 | 未记录 |", markdown)
                self.assertIn("| 最慢观测阶段 | 未记录 |", markdown)
                self.assertIn("| 结果（日志记录） | 未记录 |", markdown)
                self.assertIn("| App 状态（日志记录） | 未记录 |", markdown)

    def test_invalid_nested_measurements_are_not_displayed_as_durations(self):
        for malformed in (None, True, "15000", -1, float("nan"), float("inf"), -float("inf"), [], {}):
            with self.subTest(value=malformed):
                entry = head(
                    action={"type": [], "target": {}, "duration_ms": malformed},
                    timeout_ms=malformed,
                    timing={"phases_ms": {"bad": malformed, "valid": 0.5},
                            "slowest_phase": [], "failure_phase": {}},
                )
                _, saved, markdown = self.report([log_line(entry)])
                # Python's JSON reader also accepts NaN/Infinity. Preserve that
                # raw evidence, while refusing to present it as measured time.
                for key in ("action", "timeout_ms", "timing"):
                    self.assertEqual(json.dumps(saved["timeouts"][0][key]), json.dumps(entry[key]))
                self.assertIn("| 超预算阈值 | 未记录 |", markdown)
                self.assertIn("| 实际动作耗时 | 未记录 |", markdown)
                self.assertIn("| bad | 未记录 |", markdown)
                self.assertIn("| valid | 0.5 ms |", markdown)
                self.assertIn("| 最慢观测阶段 | 未记录 |", markdown)
                self.assertIn("| 失败观测阶段（日志记录） | 未记录 |", markdown)

    def test_partial_timing_does_not_infer_duration_slowest_or_failure_phase(self):
        _, saved, markdown = self.report([
            log_line(head(timing={"phases_ms": {"only_phase": 1234}})),
        ])
        self.assertIn("| only_phase | 1234 ms |", markdown)
        self.assertIn("| 实际动作耗时 | 未记录 |", markdown)
        self.assertIn("| 最慢观测阶段 | 未记录 |", markdown)
        self.assertNotIn("失败观测阶段", markdown)
        self.assertNotIn("action", saved["timeouts"][0])
        self.assertNotIn("slowest_phase", saved["timeouts"][0]["timing"])

    def test_zero_measurements_and_numeric_result_are_not_treated_as_missing(self):
        _, _, markdown = self.report([log_line(head(
            action={"duration_ms": 0}, timeout_ms=0, result=0, app_state=0,
            timing={"phases_ms": {"phase|with\nnewline": 0}, "slowest_phase": "phase|with\nnewline"},
        ))])
        self.assertIn("| 超预算阈值 | 0 ms |", markdown)
        self.assertIn("| 实际动作耗时 | 0 ms |", markdown)
        self.assertIn("| 结果（日志记录） | 0 |", markdown)
        self.assertIn("| App 状态（日志记录） | 0 |", markdown)
        self.assertIn("| 最慢观测阶段 | phase\\|with newline |", markdown)
        self.assertIn("| phase\\|with newline | 0 ms |", markdown)

    def test_missing_log_still_generates_empty_reports(self):
        for log_path in (None, self.directory / "missing.log"):
            with self.subTest(log_path=log_path):
                self.assertEqual(collect.read_runner_log(log_path), ([], {}))
        data, saved, markdown = self.report([])
        self.assertEqual(saved, data)
        self.assertEqual(saved["timeouts"], [])
        self.assertEqual(saved["runner"], {})
        self.assertNotIn("## 动作超时", markdown)


if __name__ == "__main__":
    unittest.main(verbosity=2)
