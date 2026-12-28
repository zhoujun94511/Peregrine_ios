"""Exercise finite paywall settlement in real Gates/Player and Runner branches."""
import test_image_exhaustion as image_suite


class PaywallExhaustionTests(image_suite.ImageExhaustionTests):
    SCENARIO_HEADER = "paywall_exhaustion_scenarios.h"
    SCENARIO_FUNCTION = "PGPaywallExhaustionScenarios"
    EVIDENCE_NAME = "paywall-exhaustion"
