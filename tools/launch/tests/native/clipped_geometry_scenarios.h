#import <Foundation/Foundation.h>

// Link clipped_geometry_scenarios.m with the production native scenario target
// and device_boundary.m, then append PGClippedGeometryScenarios() in its main.
// The same source compiles against the pre-geometry production baseline. Missing
// geometry/receipt behavior is an assertion failure, never a skipped scenario.
FOUNDATION_EXPORT NSArray<NSDictionary *> *PGClippedGeometryScenarios(void);
