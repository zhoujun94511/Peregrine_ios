"""Exercise the real optional JSONL parser and report writer, without a device."""
import copy
import importlib.util
import io
import json
import os
import pathlib
import tempfile
import unittest
from contextlib import redirect_stdout
from datetime import datetime, timezone
from unittest import mock


ROOT = pathlib.Path(__file__).resolve().parents[3]
SPEC = importlib.util.spec_from_file_location("source_collect", ROOT / "tools/crash/collect.py")
collect = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(collect)
# Run the same semantic assertions against a frozen implementation for red evidence.
# Both parser and Markdown writer must use that implementation, not the live one.
if os.environ.get("PEREGRINE_SOURCE_REPORT_IMPL"):
    report_spec = importlib.util.spec_from_file_location(
        "frozen_source_report", os.environ["PEREGRINE_SOURCE_REPORT_IMPL"])
    collect._source_report = importlib.util.module_from_spec(report_spec)
    report_spec.loader.exec_module(collect._source_report)
    collect.read_source_events = collect._source_report.read_source_events
MOMENT = datetime(2026, 11, 1, tzinfo=timezone.utc)
HEADING = "## 采集来源诊断"


def observation(**changes):
    event = dict(event_type="observation_source", diagnostics_version=1,
                 task_id="task-A", observation_id="obs-1", stage="capture_end",
                 source="stub", read_status="available", duration_ms=2.5,
                 point_nodes=dict(target=8, blocked=3, unknown=5),
                 capability="source_point_probe", source_probe_status="valid",
                 source_probe=dict(version=1, scope="eligible_probe_requests",
                                   requests=5, attempts=3, hit_test_calls=2,
                                   target=1, blocked=1, unknown=3,
                                   unknown_reasons={"budget_exhausted": 2, "exception": 1}))
    event.update(changes)
    return event


def selection(**changes):
    event = dict(event_type="source_selection", diagnostics_version=1, task_id="task-A",
                 selection_reason="verified", stub_alive=True, port_enabled=True)
    event.update(changes)
    return event


def visibility_nodes(**changes):
    fields = dict(version=1, scope="semantic_interactive_nodes", unknown=10, not_present=4, invalid=2,
                  basis=dict(public_snapshot=7, uikit_hierarchy=5, pixels=3, legacy=1))
    fields.update(changes)
    return fields


RUN_CONTEXT = dict(bundle_id="example.test", since="2026-11-01T00:00:00+00:00", until="2026-11-01T01:00:00+00:00")


def task_start(**changes):
    event = dict(event_type="task_start", task_id="task-A", timestamp="2026-11-01T00:30:00Z", result="example.test")
    event.update(changes)
    return event


class SourceReportTests(unittest.TestCase):
    def test_task_end_retains_blocked_outcome_without_claiming_completion(self):
        for reason in ("paywall_exit_exhausted", "paywall_exit_unverified"):
            diagnostics = self.parse([task_start(), dict(event_type="task_end", task_id="task-A", result=reason, end_reason=reason)])
            task = diagnostics["tasks"][0]
            self.assertTrue(task["task_end_recorded"])
            self.assertEqual(task["task_end_result"], reason)
            self.assertEqual(task["end_reason"], reason)
            _, markdown = self.report(diagnostics)
            self.assertIn(reason.replace("_", "\\_"), markdown)
            self.assertIn("不代表跑满时长", markdown)
        old = self.parse([task_start()])["tasks"][0]
        self.assertNotIn("task_end_result", old)
        self.assertNotIn("end_reason", old)

    def setUp(self):
        artifacts = os.environ.get("PEREGRINE_SOURCE_REPORT_ARTIFACTS")
        if artifacts:
            self.directory = pathlib.Path(artifacts) / self._testMethodName
            self.directory.mkdir(parents=True, exist_ok=True)
        else:
            temp = tempfile.TemporaryDirectory(prefix="peregrine-source-report-")
            self.addCleanup(temp.cleanup)
            self.directory = pathlib.Path(temp.name)
        self.serial = 0

    def parse(self, events=(), tail=""):
        self.serial += 1
        path = self.directory / ("events-%d.jsonl" % self.serial)
        content = "".join(json.dumps(e, ensure_ascii=False) + "\n" for e in events) + tail
        path.write_text(content, encoding="utf-8")
        original = path.read_bytes()
        result = collect.read_source_events(path)
        self.assertEqual(path.read_bytes(), original, "parser must never rewrite its input")
        return result

    def report(self, diagnostics=None, *, legacy=False):
        self.serial += 1
        out = self.directory / ("report-%d" % self.serial)
        summary = {"action_timeout": 0, "restart_attempts": 2}
        before = copy.deepcopy(diagnostics)
        args = (out, "example.test", MOMENT, MOMENT, [], [], [], summary, [], {}, {})
        data = collect.write_report(*args) if legacy else collect.write_report(*args, source_diagnostics=diagnostics)
        self.assertEqual(diagnostics, before)
        self.assertEqual(summary, {"action_timeout": 0, "restart_attempts": 2})
        saved = json.loads((out / "crash-report.json").read_text(encoding="utf-8"))
        self.assertEqual(data, saved)
        return saved, (out / "crash-report.md").read_text(encoding="utf-8")

    def tree_integrity(self, **changes):
        fields = dict(version=1, scope="parsed_tree", status="valid",
                      rejected_subtrees=0, reasons={})
        fields.update(changes)
        return fields

    def test_tree_integrity_reported_partial_and_legacy_unknown(self):
        valid = observation(tree_integrity=self.tree_integrity())
        invalid = observation(observation_id="bad", read_status="capture_failed",
                              tree_integrity=self.tree_integrity(status="invalid", rejected_subtrees=3,
                                                                 reasons={"geometry": 2, "children": 1}))
        for events, status, count in (([valid], "reported", 0), ([invalid], "reported", 3),
                                      ([observation()], "unreported", None),
                                      ([valid, invalid, observation(observation_id="old")], "partial", 3)):
            with self.subTest(status=status, count=count):
                result = self.parse(events)
                saved, md = self.report(result)
                aggregate = saved["observation_source"]["aggregate"]
                self.assertIn("tree_integrity_status", aggregate)
                self.assertEqual(aggregate["tree_integrity_status"], status)
                self.assertEqual(aggregate["tree_integrity_reported_captures"], sum("tree_integrity" in e for e in events))
                self.assertEqual(aggregate["tree_integrity_unreported_captures"], sum("tree_integrity" not in e for e in events))
                self.assertEqual(aggregate["tree_integrity_status_counts"].get("unreported", 0), sum("tree_integrity" not in e for e in events))
                measured = aggregate["tree_integrity"]
                self.assertEqual(None if measured is None else measured["rejected_subtrees"], count)
                self.assertEqual(result["observations"], events)
                self.assertIn("tree_integrity", md)
                self.assertIn("不证明可动作或完整 UIKit", md)
                self.assertIn(status, md)

    def test_tree_integrity_strict_rejection_through_real_report(self):
        good = self.tree_integrity(status="invalid", rejected_subtrees=1, reasons={"rect": 1})
        bad = [None, [], {}, {**good, "extra": 1}]
        for key in good:
            value = dict(good)
            del value[key]
            bad.append(value)
        for key, values in (("version", [True, 1.0, 0, 2]), ("scope", ["uikit", None]),
                            ("status", ["unknown", None, []]),
                            ("rejected_subtrees", [True, 1.0, -1, 1000000001, None]),
                            ("reasons", [None, [], {"unknown": 1}, {"rect": 0}, {"rect": -1},
                                         {"rect": True}, {"rect": 1.0}, {"rect": 1000000001},
                                         {"rect": 2}, {}, {"rect": 1, "geometry": 1}])):
            bad.extend({**good, key: value} for value in values)
        bad += [self.tree_integrity(status="invalid"), self.tree_integrity(rejected_subtrees=1, reasons={"rect": 1})]
        for fields in bad:
            with self.subTest(fields=fields):
                result = self.parse([observation(read_status="capture_failed", tree_integrity=fields)])
                saved, _ = self.report(result)
                self.assertEqual(saved["observation_source"]["statistics"]["invalid_observations"], 1)
                self.assertIsNone(result["aggregate"])
                self.assertIn("tree_integrity", result["issues"][0]["reason"])

    def test_tree_integrity_read_state_and_fixed_reasons_boundary(self):
        reasons = ("node_object", "elem_info", "rect", "visibility", "geometry", "hit_test", "children")
        for reason in reasons:
            fields = self.tree_integrity(status="invalid", rejected_subtrees=1000000000, reasons={reason: 1000000000})
            result = self.parse([observation(tree_integrity=fields, read_status="capture_failed")])
            self.assertEqual(result["statistics"]["valid_observations"], 1)
            self.assertIn("tree_integrity", result["observations"][0])
            self.assertEqual(result["observations"][0]["tree_integrity"], fields)
            self.report(result)
            result = self.parse([observation(tree_integrity=fields)])
            self.assertEqual(result["statistics"]["invalid_observations"], 1)

    def test_tree_integrity_conflicting_evidence_is_not_deduplicated(self):
        valid = observation(tree_integrity=self.tree_integrity())
        for other in (observation(), observation(tree_integrity={**self.tree_integrity(), "extra": 0}),
                      observation(read_status="capture_failed", tree_integrity=self.tree_integrity(
                          status="invalid", rejected_subtrees=1, reasons={"rect": 1}))):
            result = self.parse([valid, other])
            self.assertEqual(result["statistics"]["conflict_keys"], 1)
            self.assertIsNone(result["aggregate"])
            self.report(result)
        result = self.parse([valid, valid])
        self.assertEqual(result["statistics"]["duplicates"], 1)
        self.assertEqual(result["aggregate"]["tree_integrity_reported_captures"], 1)

    def test_legacy_call_and_explicit_none_are_identical(self):
        old = self.report(legacy=True)
        self.assertNotIn("observation_source", old[0])
        self.assertNotIn(HEADING, old[1])
        self.assertEqual(old, self.report(None))

    def test_no_input_missing_empty_and_legacy_are_uncollected(self):
        results = [collect.read_source_events(None), collect.read_source_events(""),
                   collect.read_source_events(self.directory / "missing.jsonl"), self.parse(),
                   self.parse([{"event_type": "observation_hit_test", "counts": {"target": 9}},
                               {"event_type": "task_end", "task_id": "old"}],
                              tail="source stub hitTest target=10\n")]
        for result in results:
            with self.subTest(input_status=result["input_status"]):
                self.assertEqual(result["status"], "not_collected")
                self.assertIsNone(result["aggregate"])
                data, md = self.report(result)
                self.assertEqual(data["observation_source"], result)
                self.assertIn("未采集", md)
                self.assertNotIn("| probe 请求数 | 0 |", md)

    def test_valid_zero_probe_is_distinct_from_absent(self):
        zero = dict(version=1, scope="eligible_probe_requests", requests=0,
                    attempts=0, hit_test_calls=0, target=0, blocked=0, unknown=0, unknown_reasons={})
        result = self.parse([observation(source_probe=zero, point_nodes=dict(target=0, blocked=0, unknown=0))])
        self.assertEqual(result["aggregate"]["source_probe"]["requests"], 0)
        _, md = self.report(result)
        self.assertIn("| probe 请求数 | 0 |", md)
        absent = self.parse([observation(source_probe_status="absent", source_probe=None)])
        self.assertIsNone(absent["aggregate"]["source_probe"])
        self.assertEqual(absent["statistics"]["valid_observations"], 1)
        _, md = self.report(absent)
        self.assertIn("probe 未采集", md)
        self.assertNotIn("| probe 请求数 | 0 |", md)

    def test_observations_do_not_require_selection_and_denominators_stay_separate(self):
        result = self.parse([observation()])
        aggregate = result["aggregate"]
        self.assertEqual(aggregate["point_nodes"], dict(target=8, blocked=3, unknown=5))
        self.assertEqual(aggregate["point_nodes_total"], 16)
        self.assertEqual(aggregate["source_probe"]["requests"], 5)
        self.assertEqual(aggregate["source_probe"]["unknown_reasons"], {"budget_exhausted": 2, "exception": 1})
        self.assertEqual(result["statistics"]["valid_source_selections"], 0)
        _, md = self.report(result)
        for phrase in ("capture_end", "非最终候选或步数", "节点分母", "eligible_probe_requests", "unknown 不代表可见或可达",
                       "clickable || interactive || scrollable", "未执行 PGActionFilter", "受保护页面", "不计算合并比率"):
            self.assertIn(phrase, md)
        self.assertNotIn("可见率", md)
        self.assertNotIn("命中成功率", md)

    def test_read_states_unknown_sources_and_probe_statuses(self):
        events = []
        sources = ("stub", "snapshot", "corrected", "screenshot", "snapshot-outside", "unknown")
        states = ("available", "tree_unavailable", "tree_empty", "parsed_empty", "capture_failed")
        for i, source in enumerate(sources):
            event = observation(observation_id=str(i), source=source, read_status=states[i % len(states)],
                                source_probe_status="absent" if source == "stub" else "not_applicable", source_probe=None)
            events.append(event)
        result = self.parse(events)
        self.assertEqual(result["statistics"]["valid_observations"], 6)
        self.assertEqual(result["aggregate"]["read_status_counts"]["capture_failed"], 1)
        self.assertEqual(result["aggregate"]["source_counts"]["unknown"], 1)
        self.assertIsNone(result["aggregate"]["source_probe"])
        self.report(result)

    def test_invalid_required_fields_are_excluded_without_zero_aggregate(self):
        cases = []
        for field in observation():
            if field == "event_type":
                continue
            event = observation()
            del event[field]
            cases.append(event)
        for changes in (dict(diagnostics_version=2), dict(diagnostics_version=True), dict(diagnostics_version=1.0),
                        dict(task_id=""), dict(task_id=1), dict(observation_id="  "), dict(stage="final"),
                        dict(source="future"), dict(read_status="readable"), dict(duration_ms=True), dict(duration_ms=None),
                        dict(duration_ms=-1), dict(duration_ms="3"), dict(duration_ms=float("inf")),
                        dict(duration_ms=float("nan")), dict(duration_ms=1e400),
                        dict(point_nodes={"target": True, "blocked": 0, "unknown": 0}),
                        dict(point_nodes={"target": 1.0, "blocked": 0, "unknown": 0}),
                        dict(point_nodes={"target": 0, "blocked": -1, "unknown": 0}),
                        dict(point_nodes={"target": 0, "blocked": 0}),
                        dict(capability="future"), dict(source_probe_status="future")):
            cases.append(observation(**changes))
        for event in cases:
            with self.subTest(event=event):
                result = self.parse([event])
                self.assertEqual(result["statistics"]["valid_observations"], 0)
                self.assertIsNone(result["aggregate"])
                self.assertTrue(result["issues"])
                self.report(result)

    def test_invalid_probe_arithmetic_types_versions_and_budget(self):
        changes = [dict(version=True), dict(version=1.0), dict(version=2), dict(scope="all_nodes"),
                   dict(requests=6), dict(attempts=129), dict(attempts=1), dict(hit_test_calls=1),
                   dict(attempts=6), dict(requests=1000000001, unknown=999999999),
                   dict(target=3), dict(unknown_reasons={"exception": 2}),
                   dict(unknown_reasons={"": 3}), dict(unknown_reasons={"exception": True}),
                   dict(unknown_reasons={"Upper": 3}), dict(unknown_reasons={"bad-key": 3}),
                   dict(unknown_reasons={"x" * 65: 3}),
                   dict(unknown_reasons={"r%d" % i: 0 for i in range(65)})]
        for field in ("requests", "attempts", "hit_test_calls", "target", "blocked", "unknown"):
            for value in (True, -1, 1.5, "2", None, 1000000001):
                changes.append({field: value})
        for delta in changes:
            with self.subTest(delta=delta):
                event = observation()
                event["source_probe"].update(delta)
                result = self.parse([event])
                self.assertEqual(result["statistics"]["valid_observations"], 0)
                self.assertEqual(result["statistics"]["invalid_observations"], 1)
                self.assertIsNone(result["aggregate"])
                self.report(result)

    def test_duplicate_metadata_ignored_but_conflicts_poison_entire_key(self):
        first = observation(sequence=1, timestamp="first")
        duplicate = observation(sequence=2, timestamp="second")
        conflict = observation(duration_ms=4)
        other_task = observation(task_id="task-B")
        invalid_conflict = observation(diagnostics_version=99)
        for events in ([first, duplicate, conflict, other_task], [conflict, other_task, duplicate, first],
                       [first, duplicate, invalid_conflict, other_task]):
            with self.subTest(events=events):
                result = self.parse(events)
                stats = result["statistics"]
                self.assertEqual(stats["valid_observations"], 1)
                self.assertEqual(stats["duplicates"], 1)
                self.assertEqual(stats["conflict_keys"], 1)
                self.assertEqual(stats["conflict_events"], 3)
                self.assertEqual(stats["excluded_observations"], 3)
                self.assertEqual(result["observations"][0]["task_id"], "task-B")
                self.assertEqual(result["aggregate"]["source_probe"]["requests"], 5)
                self.assertEqual(result["conflicts"][0]["task_id"], "task-A")
                _, md = self.report(result)
                self.assertIn("冲突", md)

    def test_consistent_duplicate_counts_once_and_cross_task_ids_remain_separate(self):
        result = self.parse([observation(), observation(sequence=2), observation(task_id="task-B")])
        self.assertEqual(result["statistics"]["duplicates"], 1)
        self.assertEqual(result["statistics"]["valid_observations"], 2)
        self.assertEqual(result["aggregate"]["source_probe"]["requests"], 10)
        self.report(result)

    def test_truncation_bad_json_and_non_objects_do_not_hide_valid_events(self):
        result = self.parse([observation(), [], None, 5], tail='{"event_type":"observation_source"\n')
        self.assertEqual(result["statistics"]["valid_observations"], 1)
        self.assertEqual(result["statistics"]["malformed_lines"], 4)
        self.assertEqual(result["status"], "partial")
        self.assertEqual(result["completeness"]["status"], "not_confirmed")
        _, md = self.report(result)
        self.assertIn("未确认完成", md)
        self.assertNotIn("已完成", md)

    def test_task_end_is_per_task_and_only_records_an_end_marker(self):
        result = self.parse([observation(), observation(task_id="task-B"),
                             {"event_type": "task_end", "task_id": "task-A"}])
        tasks = {t["task_id"]: t for t in result["tasks"]}
        self.assertTrue(tasks["task-A"]["task_end_recorded"])
        self.assertFalse(tasks["task-B"]["task_end_recorded"])
        self.assertEqual(result["completeness"]["status"], "not_confirmed")
        self.report(result)
        ended = self.parse([observation(), {"event_type": "task_end", "task_id": "task-A"}])
        self.assertEqual(ended["completeness"]["status"], "task_end_recorded")
        _, md = self.report(ended)
        self.assertIn("task_end 已记录", md)
        self.assertIn("不证明日志完整或运行成功", md)

    def test_selection_is_independent_and_strictly_typed(self):
        result = self.parse([selection(capabilities={"hit_test_version": 1, "diagnostics_version": 1}),
                             selection(stub_alive=1), selection(port_enabled="true"),
                             selection(selection_reason=None), selection(capabilities=[]), observation()])
        self.assertEqual(result["statistics"]["valid_source_selections"], 1)
        self.assertEqual(result["statistics"]["invalid_source_selections"], 4)
        self.assertEqual(result["statistics"]["valid_observations"], 1)
        _, md = self.report(result)
        self.assertIn("verified", md)
        only = self.parse([selection()])
        self.assertEqual(only["status"], "not_collected")
        self.assertIsNone(only["aggregate"])
        self.report(only)

    def test_html_markdown_links_pipes_and_newlines_are_escaped(self):
        attack = '<img src=x onerror=alert(1)>|\r\n[go](javascript:alert(1))`&'
        event = observation(task_id=attack, observation_id=attack)
        result = self.parse([event, selection(task_id=attack, selection_reason=attack)], tail=attack)
        before = copy.deepcopy(result)
        saved, md = self.report(result)
        self.assertEqual(result, before)
        self.assertEqual(saved["observation_source"]["observations"][0]["task_id"], attack)
        self.assertNotIn("<img", md)
        self.assertNotIn("[go](javascript:", md)
        self.assertNotIn("onerror=alert(1)>|", md)
        self.assertIn("&lt;img", md)
        self.assertIn("\\|", md)
        self.assertNotIn("\r", md)

    def test_extensions_are_filtered_and_do_not_create_false_conflicts(self):
        event = observation(extension={"target": 999})
        event["source_probe"]["extra_counter"] = 999
        event["source_probe"]["limit"] = 128
        event["point_nodes"]["extra_node"] = 999
        result = self.parse([event, observation(), selection(capabilities={"hit_test_version": 1, "extra": 999})])
        self.assertEqual(result["statistics"]["valid_observations"], 1)
        self.assertEqual(result["statistics"]["duplicates"], 1)
        self.assertNotIn("extension", result["observations"][0])
        self.assertNotIn("extra_counter", result["observations"][0]["source_probe"])
        self.assertNotIn("limit", result["observations"][0]["source_probe"])
        self.assertNotIn("extra_node", result["observations"][0]["point_nodes"])
        self.assertEqual(result["source_selections"][0]["capabilities"], {"hit_test_version": 1})
        self.report(result)

    def test_probe_count_and_reason_boundaries_and_legacy_capability(self):
        probe = dict(version=1, scope="eligible_probe_requests", requests=1000000000,
                     attempts=128, hit_test_calls=128, target=128, blocked=0,
                     unknown=999999872, unknown_reasons={"budget_exhausted": 999999872})
        result = self.parse([observation(source_probe=probe)])
        self.assertEqual(result["statistics"]["valid_observations"], 1)
        self.report(result)
        for nodes, capability in ((dict(target=1, blocked=0, unknown=0), "source_point_probe"),
                                  (dict(target=0, blocked=0, unknown=3), "point_probe_not_reported")):
            event = observation(point_nodes=nodes, source_probe_status="absent", capability=capability)
            del event["source_probe"]
            result = self.parse([event])
            self.assertEqual(result["statistics"]["valid_observations"], 1)
            self.assertIsNone(result["aggregate"]["source_probe"])
            self.report(result)

    def test_invalid_json_bytes_duplicate_keys_and_object_shapes_are_reported(self):
        result = self.parse([observation()], tail='{"event_type":"task_end","task_id":"task-A","task_id":"task-B"}\n')
        self.assertEqual(result["statistics"]["malformed_lines"], 1)
        self.assertFalse(result["tasks"][0]["task_end_recorded"])
        self.report(result)
        path = self.directory / "bad-utf8.jsonl"
        path.write_bytes(json.dumps(observation()).encode() + b'\n\xff\n')
        result = collect.read_source_events(path)
        self.assertEqual(result["statistics"]["malformed_lines"], 1)
        self.assertEqual(result["statistics"]["valid_observations"], 1)
        self.report(result)
        for changes in (dict(source=[]), dict(read_status={}), dict(stage=[]), dict(duration_ms=[]),
                        dict(source_probe_status=[]), dict(point_nodes=[]), dict(source_probe=[])):
            result = self.parse([observation(**changes)])
            self.assertEqual(result["statistics"]["valid_observations"], 0)
            self.report(result)

    def test_duration_sum_overflow_and_unreadable_path_never_become_zero(self):
        result = self.parse([observation(duration_ms=1e308), observation(observation_id="second", duration_ms=1e308)])
        self.assertEqual(result["statistics"]["valid_observations"], 2)
        self.assertIsNone(result["aggregate"]["duration_ms_total"])
        json.dumps(result, allow_nan=False)
        _, md = self.report(result)
        self.assertIn("汇总溢出", md)
        unreadable = collect.read_source_events(self.directory)
        self.assertEqual(unreadable["input_status"], "unreadable")
        self.assertIsNone(unreadable["aggregate"])
        self.report(unreadable)

    def test_selection_versions_enum_and_supported_capabilities(self):
        events = [selection(selection_reason=reason, port_enabled=reason != "port_disabled", stub_alive=reason == "verified")
                  for reason in ("port_disabled", "probe_failed", "ownership_unavailable", "ownership_mismatch", "verified", "tree_probe_lost")]
        invalid = [selection(diagnostics_version=value) for value in (None, True, 1.0, 2)]
        invalid += [selection(selection_reason="future"), selection(capabilities={"hit_test_version": True})]
        result = self.parse(events + invalid)
        self.assertEqual(result["statistics"]["valid_source_selections"], 6)
        self.assertEqual(result["statistics"]["invalid_source_selections"], 6)
        self.assertIsNone(result["aggregate"])
        self.report(result)

    def test_cross_field_source_and_probe_status_must_match_the_producer(self):
        events = [observation(source="stub", source_probe_status="not_applicable", source_probe=None)]
        for source in ("snapshot", "corrected", "screenshot", "snapshot-outside", "unknown"):
            for status in ("valid", "absent", "invalid"):
                event = observation(source=source, source_probe_status=status)
                if status != "valid":
                    event.pop("source_probe")
                events.append(event)
        for event in events:
            with self.subTest(source=event["source"], status=event["source_probe_status"]):
                result = self.parse([event])
                self.assertEqual(result["statistics"]["valid_observations"], 0)
                self.assertEqual(result["statistics"]["invalid_observations"], 1)
                self.assertIsNone(result["aggregate"])
                self.assertTrue(result["issues"])
                self.report(result)

    def test_cross_field_nonvalid_probe_payload_is_rejected_instead_of_erased(self):
        for status, source in (("absent", "stub"), ("invalid", "stub"), ("not_applicable", "snapshot")):
            for payload in (observation()["source_probe"], {}, [], "invalid"):
                event = observation(source=source, source_probe_status=status, source_probe=payload)
                result = self.parse([event])
                self.assertEqual(result["statistics"]["valid_observations"], 0)
                self.assertEqual(result["statistics"]["invalid_observations"], 1)
                self.assertIsNone(result["aggregate"])
                self.report(result)

    def test_cross_field_selection_reason_flags_must_match(self):
        for reason in ("port_disabled", "probe_failed", "ownership_unavailable", "ownership_mismatch", "verified", "tree_probe_lost"):
            expected = (reason != "port_disabled", reason == "verified")
            for port_enabled in (False, True):
                for stub_alive in (False, True):
                    if (port_enabled, stub_alive) == expected:
                        continue
                    with self.subTest(reason=reason, port=port_enabled, alive=stub_alive):
                        result = self.parse([selection(selection_reason=reason, port_enabled=port_enabled, stub_alive=stub_alive)])
                        self.assertEqual(result["statistics"]["valid_source_selections"], 0)
                        self.assertEqual(result["statistics"]["invalid_source_selections"], 1)
                        self.assertEqual(result["statistics"]["valid_observations"], 0)
                        self.assertIsNone(result["aggregate"])
                        self.report(result)

    def test_cross_field_optional_selection_capabilities_never_imply_a_probe(self):
        events = [selection(), selection(selection_reason="tree_probe_lost", stub_alive=False,
                                        capabilities={"hit_test_version": 1, "diagnostics_version": 1}),
                  selection(selection_reason="probe_failed", stub_alive=False, capabilities={"hit_test_version": 1})]
        result = self.parse(events)
        self.assertEqual(result["statistics"]["valid_source_selections"], 3)
        self.assertNotIn("capabilities", result["source_selections"][0])
        self.assertIsNone(result["aggregate"])
        self.report(result)

    def test_optional_capture_fields_survive_and_missing_means_unknown(self):
        events = [observation(), observation(observation_id="current", nodes_reused=False,
                                             node_origin_observation_id="current", attempted_source="snapshot", hierarchy_status="available"),
                  observation(observation_id="reuse", nodes_reused=True, node_origin_observation_id="earlier",
                              attempted_source="combined", hierarchy_status="failed"),
                  observation(observation_id="empty", nodes_reused=False, node_origin_observation_id=None,
                              attempted_source="screenshot", hierarchy_status="not_attempted"),
                  observation(observation_id="origin-only", node_origin_observation_id="earlier",
                              attempted_source="stub", hierarchy_status="unavailable"),
                  observation(observation_id="reuse-flag-only", nodes_reused=False),
                  observation(observation_id="reuse-null-origin", nodes_reused=True, node_origin_observation_id=None),
                  observation(observation_id="reuse-missing-origin", nodes_reused=True)]
        result = self.parse(events)
        self.assertEqual(result["statistics"]["valid_observations"], 8)
        self.assertNotIn("nodes_reused", result["observations"][0])
        self.assertEqual(result["observations"][2]["node_origin_observation_id"], "earlier")
        self.assertIsNone(result["observations"][6]["node_origin_observation_id"])
        self.assertNotIn("node_origin_observation_id", result["observations"][7])
        self.assertEqual(result["aggregate"]["node_provenance_counts"], {"current": 1, "reused": 1, "no_origin": 1, "unknown": 3, "reused_origin_unknown": 2})
        self.assertEqual(result["aggregate"]["nodes_reused_counts"], {"true": 3, "false": 3, "unknown": 2})
        self.assertEqual(result["aggregate"]["attempted_source_counts"], {"unknown": 4, "stub": 1, "snapshot": 1, "combined": 1, "screenshot": 1})
        self.assertEqual(result["aggregate"]["hierarchy_status_counts"], {"unknown": 4, "available": 1, "failed": 1, "not_attempted": 1, "unavailable": 1})
        _, md = self.report(result)
        self.assertIn("缓存复用不代表 fresh", md)
        self.assertIn("attempted_source", md)
        self.assertIn("hierarchy_status", md)
        self.assertIn("reused", md)

    def test_optional_capture_field_types_and_origin_contradictions_are_excluded(self):
        cases = [dict(attempted_source=value) for value in (None, [], "unknown", "corrected", 1)]
        cases += [dict(hierarchy_status=value) for value in (None, [], "unknown", "bad", True)]
        cases += [dict(nodes_reused=value) for value in (None, 0, 1, "true")]
        cases += [dict(node_origin_observation_id=value) for value in (True, 1, [], "", "  ")]
        cases += [dict(nodes_reused=False, node_origin_observation_id="different")]
        for changes in cases:
            with self.subTest(changes=changes):
                result = self.parse([observation(**changes)])
                self.assertEqual(result["statistics"]["valid_observations"], 0)
                self.assertEqual(result["statistics"]["invalid_observations"], 1)
                self.assertIsNone(result["aggregate"])
                self.report(result)

    def test_optional_capture_fields_participate_in_conflicts(self):
        for changes in (dict(attempted_source="stub"), dict(hierarchy_status="available"),
                        dict(nodes_reused=False), dict(node_origin_observation_id=None),
                        dict(nodes_reused=True, node_origin_observation_id="old")):
            result = self.parse([observation(), observation(**changes)])
            self.assertEqual(result["statistics"]["conflict_keys"], 1)
            self.assertEqual(result["statistics"]["valid_observations"], 0)
            self.assertIsNone(result["aggregate"])
            self.report(result)

    def test_visibility_valid_payloads_survive_for_every_source_without_changing_v1(self):
        events = [observation(observation_id=source, source=source, visibility_nodes=visibility_nodes(),
                              source_probe_status="valid" if source == "stub" else "not_applicable",
                              source_probe=observation()["source_probe"] if source == "stub" else None)
                  for source in ("stub", "snapshot", "corrected", "screenshot", "snapshot-outside", "unknown")]
        result = self.parse(events)
        saved, _ = self.report(result)
        self.assertEqual(result["diagnostics_version"], 1)
        self.assertEqual(result["statistics"]["valid_observations"], 6)
        for event in saved["observation_source"]["observations"]:
            self.assertIn("visibility_nodes", event)
            self.assertEqual(event["visibility_nodes"], visibility_nodes())
            self.assertEqual(event["diagnostics_version"], 1)
        aggregate = result["aggregate"]
        self.assertIn("visibility_nodes", aggregate)
        self.assertEqual(aggregate["visibility_nodes"], visibility_nodes(
            unknown=60, not_present=24, invalid=12,
            basis=dict(public_snapshot=42, uikit_hierarchy=30, pixels=18, legacy=6)))
        self.assertEqual(aggregate["visibility_reported_captures"], 6)
        self.assertEqual(aggregate["visibility_unreported_captures"], 0)
        self.assertEqual(aggregate["visibility_status"], "reported")
        self.assertEqual(aggregate["point_nodes_total"], 96)
        self.assertEqual(aggregate["source_probe"]["requests"], 5)

    def test_visibility_legacy_missing_stays_unreported_instead_of_zero(self):
        result = self.parse([observation(), observation(observation_id="second")])
        _, md = self.report(result)
        self.assertNotIn("visibility_nodes", result["observations"][0])
        aggregate = result["aggregate"]
        self.assertIn("visibility_nodes", aggregate)
        self.assertIsNone(aggregate["visibility_nodes"])
        self.assertEqual(aggregate["visibility_reported_captures"], 0)
        self.assertEqual(aggregate["visibility_unreported_captures"], 2)
        self.assertEqual(aggregate["visibility_status"], "unreported")
        self.assertIn("visibility_nodes 未报告", md)
        self.assertNotIn("| visibility_nodes.unknown | 0 |", md)
        self.assertNotIn("| visibility_nodes.basis.legacy | 0 |", md)

    def test_visibility_zero_is_reported_instead_of_missing(self):
        zero = visibility_nodes(unknown=0, not_present=0, invalid=0,
                                basis=dict(public_snapshot=0, uikit_hierarchy=0, pixels=0, legacy=0))
        result = self.parse([observation(visibility_nodes=zero, point_nodes=dict(target=0, blocked=0, unknown=0))])
        _, md = self.report(result)
        self.assertIn("visibility_nodes", result["aggregate"])
        self.assertEqual(result["aggregate"]["visibility_nodes"], zero)
        self.assertEqual(result["aggregate"]["visibility_status"], "reported")
        self.assertIn("| visibility_nodes.unknown | 0 |", md)

    def test_visibility_mixed_legacy_is_explicitly_partial(self):
        zero = visibility_nodes(unknown=0, not_present=0, invalid=0,
                                basis=dict(public_snapshot=0, uikit_hierarchy=0, pixels=0, legacy=0))
        result = self.parse([observation(), observation(observation_id="reported", visibility_nodes=visibility_nodes()),
                             observation(observation_id="zero", visibility_nodes=zero),
                             observation(observation_id="second-legacy")])
        _, md = self.report(result)
        self.assertEqual(result["statistics"]["valid_observations"], 4)
        self.assertEqual(result["status"], "available", "optional legacy omissions are not malformed events")
        aggregate = result["aggregate"]
        self.assertIn("visibility_nodes", aggregate)
        self.assertEqual(aggregate["visibility_nodes"], visibility_nodes())
        self.assertEqual(aggregate["visibility_reported_captures"], 2)
        self.assertEqual(aggregate["visibility_unreported_captures"], 2)
        self.assertEqual(aggregate["visibility_status"], "partial")
        self.assertNotIn("visibility_nodes", result["observations"][0])
        self.assertIn("partial", md)
        self.assertIn("仅汇总已报告部分", md)
        self.assertIn("| visibility_reported_captures | 2 |", md)
        self.assertIn("| visibility_unreported_captures | 2 |", md)

    def test_visibility_counts_are_exact_nonnegative_integers_without_probe_budget_limits(self):
        count = 10 ** 30
        payload = visibility_nodes(unknown=count, not_present=0, invalid=0,
                                   basis=dict(public_snapshot=count, uikit_hierarchy=0, pixels=0, legacy=0))
        result = self.parse([observation(visibility_nodes=payload),
                             observation(observation_id="second", visibility_nodes=payload)])
        self.report(result)
        self.assertEqual(result["statistics"]["valid_observations"], 2)
        self.assertIn("visibility_nodes", result["aggregate"])
        self.assertEqual(result["aggregate"]["visibility_nodes"]["unknown"], 2 * count)
        self.assertEqual(result["aggregate"]["visibility_nodes"]["basis"]["public_snapshot"], 2 * count)

    def test_visibility_required_nested_types_versions_and_sums_are_rejected(self):
        bad = [None, [], True, 1, "payload"]
        valid = visibility_nodes()
        for field in valid:
            payload = visibility_nodes()
            del payload[field]
            bad.append(payload)
        for value in (None, True, False, 1.0, 2, -1, "1", [], {}):
            bad.append(visibility_nodes(version=value))
        for value in (None, True, "all_nodes", "eligible_probe_requests", [], {}):
            bad.append(visibility_nodes(scope=value))
        for value in (None, True, [], "basis"):
            bad.append(visibility_nodes(basis=value))
        for field in ("unknown", "not_present", "invalid"):
            for value in (True, False, -1, 1.0, 0.5, "2", None, [], {}):
                bad.append(visibility_nodes(**{field: value}))
        for field in valid["basis"]:
            payload = visibility_nodes()
            del payload["basis"][field]
            bad.append(payload)
            for value in (True, False, -1, 1.0, 0.5, "2", None, [], {}):
                payload = visibility_nodes()
                payload["basis"][field] = value
                bad.append(payload)
        bad += [visibility_nodes(unknown=11), visibility_nodes(invalid=0),
                visibility_nodes(basis=dict(public_snapshot=8, uikit_hierarchy=5, pixels=3, legacy=1))]
        events = [observation(observation_id="bad-%d" % i, visibility_nodes=payload) for i, payload in enumerate(bad)]
        result = self.parse(events)
        _, md = self.report(result)
        self.assertEqual(result["statistics"]["invalid_observations"], len(bad))
        self.assertEqual(result["statistics"]["valid_observations"], 0)
        self.assertEqual(result["statistics"]["excluded_observations"], len(bad))
        self.assertIsNone(result["aggregate"])
        self.assertEqual(len(result["issues"]), len(bad))
        self.assertTrue(all("visibility_nodes" in issue["reason"] for issue in result["issues"]))
        self.assertIn("visibility_nodes", md)
        self.assertNotIn("| visibility_nodes.unknown | 0 |", md)

    def test_visibility_extensions_are_whitelisted_before_deduplication_and_never_leak(self):
        secret = "PRIVATE_VISIBILITY_EXTENSION_DO_NOT_EXPORT"
        event = observation(visibility_nodes=visibility_nodes(), visibility_extra=secret)
        event["visibility_nodes"]["extension"] = {secret: [secret]}
        event["visibility_nodes"]["basis"]["extension"] = {secret: secret}
        clean = observation(visibility_nodes=visibility_nodes())
        result = self.parse([event, clean])
        saved, md = self.report(result)
        self.assertEqual(result["statistics"]["valid_observations"], 1)
        self.assertEqual(result["statistics"]["duplicates"], 1)
        self.assertEqual(result["statistics"]["conflict_keys"], 0)
        self.assertIn("visibility_nodes", result["observations"][0])
        self.assertEqual(result["observations"][0]["visibility_nodes"], visibility_nodes())
        self.assertNotIn(secret, json.dumps(saved, ensure_ascii=False) + md)

    def test_visibility_extensions_cannot_fill_missing_or_fix_inconsistent_counts(self):
        missing = visibility_nodes()
        del missing["basis"]["legacy"]
        missing["basis"]["extension"] = 1
        inconsistent = visibility_nodes()
        inconsistent["basis"]["legacy"] = 0
        inconsistent["basis"]["extension"] = 1
        result = self.parse([observation(observation_id="missing", visibility_nodes=missing),
                             observation(observation_id="inconsistent", visibility_nodes=inconsistent)])
        self.report(result)
        self.assertEqual(result["statistics"]["invalid_observations"], 2)
        self.assertIsNone(result["aggregate"])

    def test_visibility_presence_and_known_fields_participate_in_whole_key_conflicts(self):
        first = observation(visibility_nodes=visibility_nodes())
        changed_counts = visibility_nodes(unknown=11, not_present=3)
        changed_basis = visibility_nodes(basis=dict(public_snapshot=6, uikit_hierarchy=6, pixels=3, legacy=1))
        others = [observation(), observation(visibility_nodes=changed_counts),
                  observation(visibility_nodes=changed_basis), observation(visibility_nodes=None),
                  observation(visibility_nodes=visibility_nodes(version=2))]
        for other in others:
            for pair in ([first, other], [other, first]):
                with self.subTest(other=other, first=pair[0] is first):
                    result = self.parse(pair + [observation(task_id="task-B", visibility_nodes=visibility_nodes())])
                    self.report(result)
                    self.assertEqual(result["statistics"]["conflict_keys"], 1)
                    self.assertEqual(result["statistics"]["conflict_events"], 2)
                    self.assertEqual(result["statistics"]["valid_observations"], 1)
                    self.assertEqual(result["statistics"]["excluded_observations"], 2)
                    self.assertEqual(result["observations"][0]["task_id"], "task-B")
                    self.assertEqual(result["aggregate"]["visibility_reported_captures"], 1)
                    self.assertEqual(result["aggregate"]["visibility_nodes"], visibility_nodes())

    def test_visibility_aggregation_uses_unique_associated_captures_only(self):
        events = [task_start(), observation(visibility_nodes=visibility_nodes()),
                  observation(visibility_nodes=visibility_nodes(), sequence=2),
                  observation(observation_id="legacy"),
                  observation(observation_id="invalid", visibility_nodes=visibility_nodes(version=2)),
                  task_start(task_id="task-B", result="other.app"),
                  observation(task_id="task-B", visibility_nodes=visibility_nodes()),
                  observation(task_id="task-B", observation_id="legacy")]
        result = self.associated(events)
        self.report(result)
        self.assertEqual(result["statistics"]["valid_observations"], 2)
        self.assertEqual(result["statistics"]["duplicates"], 1)
        self.assertEqual(result["statistics"]["invalid_observations"], 1)
        self.assertEqual(result["statistics"]["association_excluded_observations"], 2)
        self.assertEqual(result["aggregate"]["visibility_nodes"], visibility_nodes())
        self.assertEqual(result["aggregate"]["visibility_reported_captures"], 1)
        self.assertEqual(result["aggregate"]["visibility_unreported_captures"], 1)
        self.assertEqual(result["aggregate"]["visibility_status"], "partial")

    def test_visibility_markdown_explains_denominator_and_source_capability_only(self):
        result = self.parse([observation(visibility_nodes=visibility_nodes())])
        _, md = self.report(result)
        for phrase in ("semantic_interactive_nodes", "clickable || interactive || scrollable",
                       "unknown 不等于无遮挡", "basis 只说明来源能力", "不是独立控件", "不代表覆盖率",
                       "visibility_nodes.not_present", "visibility_nodes.invalid",
                       "visibility_nodes.basis.public_snapshot", "visibility_nodes.basis.uikit_hierarchy",
                       "visibility_nodes.basis.pixels", "visibility_nodes.basis.legacy"):
            self.assertIn(phrase, md)
        self.assertNotIn("可见率", md)
        self.assertNotIn("无遮挡率", md)

    def launch_modules(self):
        """Import the real entry points with isolated state and no running server."""
        def load(name, path):
            spec = importlib.util.spec_from_file_location(name, path)
            module = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(module)
            return module
        launch = ROOT / "tools/launch"
        with mock.patch.object(collect.sys, "path", [str(launch), *collect.sys.path]):
            core = load("source_launch_core", launch / "core.py")
            with mock.patch.dict(collect.sys.modules, {"core": core}), \
                 mock.patch.object(core, "RUN_DIR", str(self.directory)), \
                 mock.patch.object(core, "run_command", side_effect=AssertionError("unexpected external command")):
                perf = load("source_launch_perf", launch / "perf.py")
                with mock.patch.dict(collect.sys.modules, {"perf": perf}):
                    cli = load("source_launch_cli", launch / "cli.py")
                    server = load("source_launch_server", launch / "server.py")
        return core, cli, server

    def test_wiring_core_command_is_explicit_and_old_output_is_identical(self):
        core, _, _ = self.launch_modules()
        args = ("offline", "example.test", "123", "run.log", "crash")
        expected = [collect.sys.executable, core.COLLECT_PATH, "--udid", "offline", "--bundle-id", "example.test",
                    "--since", "123", "--log", "run.log", "--out", "crash"]
        self.assertEqual(core.collect_command(*args), expected)
        self.assertEqual(core.collect_command(*args, events_path=None), expected)
        explicit = self.directory / "path with spaces/peregrine-events.jsonl"
        command = core.collect_command(*args, events_path=explicit)
        self.assertEqual(command, expected + ["--events", str(explicit)])
        self.assertFalse(explicit.exists(), "building a command must not touch its input path")

    def wiring_case(self, entry, pull_result):
        core, cli, server = self.launch_modules()
        with mock.patch.object(core, "ROUNDS_DIR", str(self.directory / "rounds")):
            old = core.run_paths("20261101-000001")
            paths = core.run_paths("20261101-000002")
        previous = pathlib.Path(old["device"]) / "peregrine-events.jsonl"
        previous.parent.mkdir(parents=True, exist_ok=True)
        previous.write_text(json.dumps(observation(task_id="previous-task")) + "\n")
        events = pathlib.Path(paths["device"]) / "peregrine-events.jsonl"
        order = []

        def pull(udid, bundle_id, destination):
            self.assertEqual(destination, paths["device"])
            order.append("pull")
            if pull_result == "failed":
                raise RuntimeError("fixture pull failed")
            if pull_result == "missing":
                return [], ["peregrine-events.jsonl"]
            events.parent.mkdir(parents=True, exist_ok=True)
            events.write_text(json.dumps(task_start(task_id="current-task", timestamp="1970-01-01T00:02:03Z")) + "\n" +
                              json.dumps(observation(task_id="current-task")) + "\n")
            return ["peregrine-events.jsonl"], []

        def run_report(command, **kwargs):
            order.append("collect")
            self.assertEqual(order, ["pull", "collect"])
            self.assertIn("--events", command)
            self.assertEqual(command[command.index("--events") + 1], str(events))
            self.assertNotIn(str(previous), command)
            with mock.patch.object(collect.sys, "argv", [*command[1:], "--settle", "0"]), \
                 mock.patch.object(collect, "device_flags", return_value=[]), \
                 mock.patch.object(collect, "app_record", return_value={"executable": "offline"}), \
                 mock.patch.object(collect, "device_record", return_value={}), \
                 mock.patch.object(collect, "pull_reports", return_value=None), redirect_stdout(io.StringIO()):
                self.assertEqual(collect.main(), 0)
            return collect.subprocess.CompletedProcess(command, 0, stdout="fixture collect complete\n")

        if entry == "cli":
            with mock.patch.object(cli, "pull_device_files", side_effect=pull), \
                 mock.patch.object(cli, "is_simulator", return_value=False), \
                 mock.patch.object(cli.subprocess, "run", side_effect=run_report), redirect_stdout(io.StringIO()):
                cli.collect("offline", "example.test", "123", paths)
        else:
            session = server.RUNNER
            session.prefs = {"collected": False}
            session.proc = None
            # This wiring fixture represents a completed round with a known end.
            crash = dict(udid="offline", bundleId="example.test", since="123", until="124", out=paths["crash"], deviceOut=paths["device"])
            with mock.patch.object(server, "pull_device_files", side_effect=pull), \
                 mock.patch.object(server, "is_simulator", return_value=False), \
                 mock.patch.object(server, "save_state"), \
                 mock.patch.object(server.subprocess, "run", side_effect=run_report):
                if entry == "server_resume":
                    session._collect_when_done(None, paths["log"], crash)
                else:
                    # End the actual output loop at EOF; OS interaction stays mocked.
                    with mock.patch.object(server.os, "read", return_value=b""), mock.patch.object(server.os, "close"):
                        session._read_output(123, paths["log"], None, crash, "")
        self.assertEqual(order, ["pull", "collect"])
        data = json.loads((pathlib.Path(paths["crash"]) / "crash-report.json").read_text(encoding="utf-8"))
        diagnostics = data["observation_source"]
        if pull_result == "available":
            self.assertEqual(diagnostics["statistics"]["valid_observations"], 1)
            self.assertEqual(diagnostics["observations"][0]["task_id"], "current-task")
        else:
            self.assertEqual(diagnostics["input_status"], "missing")
            self.assertEqual(diagnostics["status"], "not_collected")
            self.assertIsNone(diagnostics["aggregate"])
        self.assertEqual(json.loads(previous.read_text(encoding="utf-8"))["task_id"], "previous-task")

    def test_wiring_cli_pulls_then_reports_current_events(self):
        self.wiring_case("cli", "available")

    def test_wiring_cli_pull_failure_does_not_reuse_previous_events(self):
        self.wiring_case("cli", "failed")

    def test_wiring_server_pulls_then_reports_current_events(self):
        self.wiring_case("server", "available")

    def test_wiring_server_missing_events_does_not_reuse_previous_events(self):
        self.wiring_case("server", "missing")

    def test_wiring_server_resume_pull_failure_reports_uncollected(self):
        self.wiring_case("server_resume", "failed")

    def test_cli_only_reads_the_explicit_events_path(self):
        self.parse([task_start(), observation()])  # This nearby file must never be auto-discovered.
        explicit = self.directory / "events-1.jsonl"
        for flag in ([], ["--events", str(explicit)]):
            self.serial += 1
            out = self.directory / ("cli-%d" % self.serial)
            argv = ["collect.py", "--udid", "offline", "--bundle-id", "example.test",
                    "--since", "2026-11-01T00:00:00Z", "--until", "2026-11-01T01:00:00Z",
                    "--settle", "0", "--out", str(out), *flag]
            with mock.patch.object(collect.sys, "argv", argv), \
                 mock.patch.object(collect, "device_flags", return_value=[]), \
                 mock.patch.object(collect, "app_record", return_value={"executable": "offline"}), \
                 mock.patch.object(collect, "device_record", return_value={}), \
                 mock.patch.object(collect, "pull_reports", return_value=None), \
                 mock.patch.object(collect, "read_source_events", wraps=collect.read_source_events) as reader:
                self.assertEqual(collect.main(), 0)
            saved = json.loads((out / "crash-report.json").read_text(encoding="utf-8"))
            if flag:
                reader.assert_called_once_with(str(explicit), expected_run=RUN_CONTEXT)
                self.assertEqual(saved["observation_source"]["statistics"]["valid_observations"], 1)
            else:
                reader.assert_not_called()
                self.assertNotIn("observation_source", saved)

    def association_file(self, events, tail=""):
        self.serial += 1
        path = self.directory / ("association-%d.jsonl" % self.serial)
        path.write_text("".join(json.dumps(event) + "\n" for event in events) + tail)
        return path

    def associated(self, events, context=None, tail=""):
        path = self.association_file(events, tail)
        before = path.read_bytes()
        context = copy.deepcopy(RUN_CONTEXT if context is None else context)
        frozen = copy.deepcopy(context)
        result = collect.read_source_events(path, expected_run=context)
        self.assertEqual(path.read_bytes(), before)
        self.assertEqual(context, frozen)
        return result

    def association_main(self, events):
        path = self.association_file(events)
        out = self.directory / "actual-main-report"
        argv = ["collect.py", "--udid", "offline", "--bundle-id", "example.test",
                "--since", RUN_CONTEXT["since"].replace("+00:00", "Z"), "--until", RUN_CONTEXT["until"].replace("+00:00", "Z"),
                "--settle", "0", "--events", str(path), "--out", str(out)]
        before = path.read_bytes()
        with mock.patch.object(collect.sys, "argv", argv), \
             mock.patch.object(collect, "device_flags", return_value=[]), \
             mock.patch.object(collect, "app_record", return_value={"executable": "offline"}), \
             mock.patch.object(collect, "device_record", return_value={}), \
             mock.patch.object(collect, "pull_reports", return_value=None), redirect_stdout(io.StringIO()):
            self.assertEqual(collect.main(), 0)
        self.assertEqual(path.read_bytes(), before)
        return json.loads((out / "crash-report.json").read_text(encoding="utf-8"))["observation_source"], (out / "crash-report.md").read_text(encoding="utf-8")

    def test_association_actual_main_rejects_previous_run_events_in_new_directory(self):
        result, md = self.association_main([task_start(timestamp="2026-10-31T23:59:59Z"), observation(), selection(),
                                           dict(event_type="task_end", task_id="task-A")])
        self.assertIsNone(result["aggregate"], "old task_start must not be attributed to the new run by its local path")
        self.assertEqual(result["observations"], [])
        self.assertEqual(result["source_selections"], [])
        self.assertEqual(result["statistics"]["invalid_observations"], 0)
        self.assertEqual(result["statistics"]["association_excluded_observations"], 1)
        self.assertEqual(result["statistics"]["association_excluded_source_selections"], 1)
        self.assertIn("association_unverified", md)
        self.assertNotIn("| probe 请求数 | 0 |", md)

    def test_association_actual_main_accepts_matching_start_but_never_asserts_build_or_completeness(self):
        result, md = self.association_main([task_start(), observation(), selection()])
        self.assertEqual(result["statistics"]["valid_observations"], 1)
        self.assertEqual(result["association"]["status"], "matched")
        self.assertEqual(result["association"]["expected_run"], RUN_CONTEXT)
        self.assertEqual(result["completeness"]["status"], "not_confirmed")
        self.assertIn("不证明日志完整或当前 build", md)

    def test_association_missing_invalid_and_wrong_target_starts_are_separate_from_diagnostic_errors(self):
        starts = [[], [task_start(result="other.app")], [task_start(result=None)],
                  [task_start(timestamp=None)], [task_start(timestamp="2026-11-01T00:30:00")],
                  [task_start(timestamp="NaN")], [task_start(timestamp=123)],
                  [task_start(timestamp="2026-11-01T01:00:00.001Z")]]
        for records in starts:
            with self.subTest(records=records):
                result = self.associated(records + [observation(), selection()])
                self.assertIsNone(result["aggregate"])
                self.assertEqual(result["statistics"]["invalid_observations"], 0)
                self.assertEqual(result["statistics"]["invalid_source_selections"], 0)
                self.assertEqual(result["statistics"]["association_excluded_observations"], 1)
                self.assertEqual(result["statistics"]["association_excluded_source_selections"], 1)
                self.assertEqual(result["status"], "association_unverified")
                self.report(result)

    def test_association_conflicting_starts_poison_task_independently_of_other_tasks(self):
        for second in (task_start(result="other.app"), task_start(timestamp="2026-11-01T00:31:00Z"), task_start(timestamp=None)):
            result = self.associated([task_start(), second, observation(), selection(),
                                      task_start(task_id="task-B"), observation(task_id="task-B"), selection(task_id="task-B")])
            self.assertEqual([event["task_id"] for event in result["observations"]], ["task-B"])
            self.assertEqual([event["task_id"] for event in result["source_selections"]], ["task-B"])
            self.assertEqual(result["statistics"]["association_excluded_observations"], 1)
            self.assertEqual(result["statistics"]["invalid_observations"], 0)
            self.assertEqual(result["status"], "partial")
            self.assertEqual(result["tasks"][0]["association"]["reason"], "conflicting_task_start")
            self.report(result)

    def test_association_duplicate_starts_and_inclusive_timezone_boundaries(self):
        for timestamp in (RUN_CONTEXT["since"], RUN_CONTEXT["until"], "2026-11-01T08:00:00+08:00"):
            result = self.associated([task_start(timestamp=timestamp), task_start(timestamp=timestamp, sequence=999), observation()])
            self.assertEqual(result["statistics"]["valid_observations"], 1)
            self.assertEqual(result["statistics"]["association_duplicate_task_starts"], 1)
            self.report(result)
        result = self.associated([task_start(timestamp="2026-10-31T23:59:59.999Z"), observation()])
        self.assertIsNone(result["aggregate"])

    def test_association_invalid_expected_windows_fail_closed_without_mutating_inputs(self):
        for changes in (dict(since="2026-11-01T00:00:00"), dict(until="Infinity"), dict(since=True),
                        dict(since=float("nan")), dict(until=None), dict(bundle_id=""),
                        dict(since="2026-11-02T00:00:00Z")):
            context = {**RUN_CONTEXT, **changes}
            result = self.associated([task_start(), observation()], context)
            self.assertIsNone(result["aggregate"])
            self.assertEqual(result["statistics"]["association_excluded_observations"], 1)
            self.assertEqual(result["statistics"]["invalid_observations"], 0)
            json.dumps(result, allow_nan=False)
            self.report(result)

    def test_association_matching_task_with_truncated_tail_remains_partial(self):
        result = self.associated([task_start(), observation()], tail='{"event_type":"task_end"')
        self.assertEqual(result["statistics"]["valid_observations"], 1)
        self.assertEqual(result["statistics"]["malformed_lines"], 1)
        self.assertEqual(result["status"], "partial")
        self.assertEqual(result["completeness"]["status"], "not_confirmed")
        self.report(result)

    def test_association_offline_default_preserves_events_but_never_claims_current_run(self):
        result = self.parse([observation(), selection()])
        self.assertEqual(result["statistics"]["valid_observations"], 1)
        self.assertEqual(result["association"]["status"], "association_unverified")
        self.assertEqual(result["statistics"]["association_unverified_observations"], 1)
        _, md = self.report(result)
        self.assertIn("不可凭文件路径认定本轮", md)

    def bounded_launcher_report(self, entry, event_epoch, stored_until=""):
        """Real entry -> pull -> actual collector/parser; clock moves during pull."""
        _core, cli, server = self.launch_modules()
        self.serial += 1
        directory = self.directory / ("bounded-%d" % self.serial)
        directory.mkdir()
        paths = {"device": str(directory / "device"), "crash": str(directory / "crash"), "log": str(directory / "run.log")}
        clock, commands, states = [1000.25], [], []
        events = pathlib.Path(paths["device"]) / "peregrine-events.jsonl"
        def pull(*_args):
            clock[0] = 2000.0  # A later test can finish before collection completes.
            events.parent.mkdir()
            timestamp = datetime.fromtimestamp(event_epoch, timezone.utc).isoformat()
            events.write_text(json.dumps(task_start(timestamp=timestamp)) + "\n" + json.dumps(observation()) + "\n")
            return [events.name], []
        def report(command, **_kwargs):
            commands.append(command)
            with mock.patch.object(collect.sys, "argv", [*command[1:], "--settle", "0"]), \
                 mock.patch.object(collect, "device_flags", return_value=[]), \
                 mock.patch.object(collect, "app_record", return_value={"executable": "offline"}), \
                 mock.patch.object(collect, "device_record", return_value={}), \
                 mock.patch.object(collect, "pull_reports", return_value=None), redirect_stdout(io.StringIO()):
                self.assertEqual(collect.main(), 0)
            return collect.subprocess.CompletedProcess(command, 0, stdout="bounded collect\n")
        module = cli if entry == "cli" else server
        with mock.patch.object(module.time, "time", side_effect=lambda: clock[0]), \
             mock.patch.object(module, "pull_device_files", side_effect=pull), \
             mock.patch.object(module, "is_simulator", return_value=False), \
             mock.patch.object(module.subprocess, "run", side_effect=report), redirect_stdout(io.StringIO()):
            if entry == "cli":
                cli.collect("offline", "example.test", "100", paths)
            else:
                session = server.RUNNER
                proc = mock.Mock() if entry == "server" else None
                if proc is not None:
                    proc.wait.return_value = proc.poll.return_value = 0
                session.proc = proc
                session.prefs = {"collected": False, "since": "100", "until": stored_until}
                crash = dict(udid="offline", bundleId="example.test", since="100", until=stored_until,
                             out=paths["crash"], deviceOut=paths["device"])
                with mock.patch.object(server, "save_state", side_effect=lambda state: states.append(copy.deepcopy(state))):
                    if entry == "server":
                        with mock.patch.object(server.os, "read", return_value=b""), mock.patch.object(server.os, "close"):
                            session._read_output(123, paths["log"], proc, crash, "")
                    else:
                        session._collect_when_done(proc, paths["log"], crash)
        self.assertEqual(len(commands), 1)
        saved = json.loads((pathlib.Path(paths["crash"]) / "crash-report.json").read_text(encoding="utf-8"))["observation_source"]
        return saved, commands[0], states

    def test_collection_cli_freezes_upper_bound_before_pull(self):
        result, command, _ = self.bounded_launcher_report("cli", 1500)
        self.assertIsNone(result["aggregate"])
        self.assertEqual(command[command.index("--until") + 1], "1000.25")

    def test_collection_server_persists_end_before_pull_and_excludes_later_task(self):
        result, command, states = self.bounded_launcher_report("server", 1500)
        self.assertIsNone(result["aggregate"])
        self.assertEqual(command[command.index("--until") + 1], "1000.25")
        self.assertTrue(any(state.get("until") == "1000.25" for state in states))

    def test_collection_resume_uses_original_end_even_after_later_task(self):
        result, command, _ = self.bounded_launcher_report("resume", 1500, "1000.25")
        self.assertIsNone(result["aggregate"])
        self.assertEqual(command[command.index("--until") + 1], "1000.25")

    def test_collection_resume_without_observed_end_cannot_claim_current_run(self):
        result, _, states = self.bounded_launcher_report("resume", 1500)
        self.assertEqual(result["status"], "association_unverified")
        self.assertIsNone(result["aggregate"])
        self.assertTrue(all(not state.get("until") for state in states))

    def test_collection_matching_task_with_frozen_end_stays_available(self):
        for entry in ("cli", "server", "resume"):
            result, _, _ = self.bounded_launcher_report(entry, 700, "1000.25")
            self.assertEqual(result["status"], "available")
            self.assertEqual(result["statistics"]["valid_observations"], 1)

    def test_collection_end_survives_state_reload_and_legacy_missing_stays_unknown(self):
        _, _, server = self.launch_modules()
        path = str(self.directory / "end-state.json")
        with mock.patch.object(server, "STATE_PATH", path):
            server.save_state({"until": "1000.25", "collected": False})
            self.assertEqual(server.load_state()["until"], "1000.25")
            server.save_state({"collected": False})
            self.assertEqual(server.load_state()["until"], "")

    def test_collection_command_optional_end_preserves_old_argv(self):
        core, _, _ = self.launch_modules()
        args = ("offline", "example.test", "100", "run.log", "crash")
        old = core.collect_command(*args)
        self.assertEqual(core.collect_command(*args, until="1000.25"), old + ["--until", "1000.25"])
        self.assertEqual(core.collect_command(*args, until=None), old)


if __name__ == "__main__":
    unittest.main()
