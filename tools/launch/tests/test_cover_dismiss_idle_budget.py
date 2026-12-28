"""Source-level contract: the cover-dismiss SWIPE must run under the XCTest idle budget.

Three real runs (NetEase 163116, Subway Surfers 170120, Bilibili 182102) tripped the host `pulse stalled`
watchdog because the cover-dismiss gesture (`act == "SWIPE"`, action_id DISMISS) was injected with no idle
bound: the idle-budget act lists contained SWIPE_UP/DOWN/LEFT/RIGHT but not plain SWIPE, so the injection
could block for minutes on a covered/unreadable foreground.
"""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
PLAYER = (ROOT / "Peregrine/peregrine-runner/run/PGOperatePlayer.m").read_text(encoding="utf-8")
OUTSIDE = (ROOT / "Peregrine/peregrine-runner/gate/PGOutsideGate.m").read_text(encoding="utf-8")


class CoverDismissIdleBudgetContract(unittest.TestCase):
    def test_outside_gate_dismisses_with_plain_swipe(self):
        self.assertIn('@"SWIPE"', OUTSIDE)

    def test_both_idle_budget_lists_include_plain_swipe(self):
        for name in ("ordinaryInput", "protectedInput"):
            match = re.search(r"BOOL %s=.*?containsObject:act\.uppercaseString\];" % name, PLAYER, re.S)
            self.assertIsNotNone(match, name)
            self.assertIn('@"SWIPE",', match.group(0), f"{name} must idle-bound plain SWIPE")


if __name__ == "__main__":
    unittest.main()
