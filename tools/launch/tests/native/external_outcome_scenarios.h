#import <Foundation/Foundation.h>

// Production Memory scenarios only: no main, device transport, or runner replacement.
// Each result contains name/passed and, on failure, reason. Old production builds
// use conservative API fallbacks so missing capabilities fail at runtime assertions.
FOUNDATION_EXPORT NSArray<NSDictionary *> *PGExternalOutcomeScenarios(void);
