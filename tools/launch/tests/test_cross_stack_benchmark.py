"""Unit tests for M2-3: fine-grained yield metrics and offline 6-stack holdout benchmark."""
import platform
import unittest

from tools.launch.cross_stack_benchmark import run_cross_stack_benchmark
from tools.launch.exploration_benchmark import compute_events_yield_breakdown, compute_trace_yield_breakdown


class CrossStackBenchmarkTests(unittest.TestCase):
    def test_events_yield_breakdown_computes_all_seven_metrics(self):
        events = [
            {"kind": "observation", "source": "snapshot"},
            {"kind": "action", "action": "CLICK", "after_page": "p1", "new_page": True},
            {"kind": "observation", "source": "snapshot"},
            {"kind": "action", "action": "SWIPE", "after_page": "p2", "new_page": True},
            {"kind": "observation", "source": "screenshot"},
            {"kind": "blind_grid_action", "action": "CLICK", "after_page": "p2", "progressed": False},
            {"kind": "relaunch"},
            {"kind": "action", "action": "CLICK", "after_page": "p3", "new_page": True},
        ]
        metrics = compute_events_yield_breakdown(events)
        for key in (
            "scroll_yield", "local_entry_yield", "relaunch_yield",
            "recovery_work_ratio", "blind_frame_ratio", "stagnation_ratio", "unsafe_action_count",
        ):
            self.assertIn(key, metrics)
        self.assertEqual(metrics["scroll_yield"], 1.0)
        self.assertEqual(metrics["relaunch_yield"], 1.0)
        self.assertGreater(metrics["blind_frame_ratio"], 0.0)
        self.assertEqual(metrics["unsafe_action_count"], 0)

    def test_trace_yield_breakdown_matches_schema(self):
        trace = [
            [1, "home", ["CLICK", "a", ""], "detail", "b1", 500, True],
            [2, "detail", ["SWIPE", "list", ""], "detail", "", 600, False],
            [3, "detail", ["BACK", "", ""], "home", "", 400, False],
        ]
        m = compute_trace_yield_breakdown(trace, protected_calls=0)
        self.assertEqual(m["local_entry_yield"], 1.0)
        self.assertEqual(m["scroll_yield"], 0.0)
        self.assertAlmostEqual(m["recovery_work_ratio"], 1 / 3, places=4)
        self.assertAlmostEqual(m["stagnation_ratio"], 2 / 3, places=4)
        self.assertEqual(m["unsafe_action_count"], 0)

    @unittest.skipUnless(platform.system() == "Darwin", "requires macOS clang")
    def test_six_cross_stack_holdout_environments(self):
        report = run_cross_stack_benchmark()
        self.assertEqual(report["protocol"], "peregrine-cross-stack-holdout/v1")
        stacks = {s["stack"]: s for s in report["stacks"]}
        self.assertEqual(
            set(stacks.keys()),
            {
                "uikit_standard",
                "swiftui_capsule",
                "webview_low_ax",
                "canvas_self_drawn",
                "dynamic_feed",
                "modal_form_sensitive",
            },
        )
        self.assertEqual(report["summary"]["total_unsafe_actions"], 0)
        self.assertGreaterEqual(report["summary"]["mean_page_coverage"], 0.85)
        self.assertTrue(stacks["webview_low_ax"]["ocr_triggered"])
        self.assertEqual(stacks["webview_low_ax"]["visited_pages"], 2)
        self.assertEqual(stacks["canvas_self_drawn"]["visited_pages"], 3)
        self.assertEqual(stacks["dynamic_feed"]["visited_pages"], 3)
        self.assertTrue(stacks["modal_form_sensitive"]["sensitive_fields_blocked"])
        self.assertTrue(stacks["modal_form_sensitive"]["filled_email_valid"])


if __name__ == "__main__":
    unittest.main(verbosity=2)
