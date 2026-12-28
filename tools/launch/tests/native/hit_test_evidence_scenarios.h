#import <Foundation/Foundation.h>

// Frozen contract scenarios; main/harness integration is intentionally separate.
// Link with production sources and native/device_boundary.m. No new hit-test
// header is required: this source must also compile against the frozen baseline
// at tools/launch/.local/interaction-evidence-20261101/baseline/Peregrine.
// Missing behavior is a failed assertion, never a skipped scenario.
// Shared UIKit fixture targets also pass production semantic-safety filters
// and Player/receipt checks before device admission.
FOUNDATION_EXPORT NSArray<NSDictionary *> *PGHitTestEvidenceScenarios(void);
