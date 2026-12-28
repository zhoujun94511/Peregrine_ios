#import <Foundation/Foundation.h>

// The harness owns registration and source selection. These scenarios use only
// APIs already present in injection-boundary-20261101/baseline/Peregrine.
// Includes URL preparation and throwing synchronous diagnostics before injection.
// Restart checks include the production counter and recovery-ledger time origin.
FOUNDATION_EXPORT NSArray<NSDictionary *> *PGInjectionBoundaryScenarios(void);
