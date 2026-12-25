#import <Foundation/Foundation.h>

// Shared fixture inputs: host production-safety preflight and the real UIKit
// fixture consume exactly the same action names. This is test data only.
static inline NSArray<NSDictionary *> *PGHitFixtureTargets(void)
{
    return @[
        @{@"identifier":@"hit.primary", @"label":@"Primary target", @"reachable":@YES},
        @{@"identifier":@"hit.intercepted", @"label":@"Intercepted target", @"reachable":@NO},
        @{@"identifier":@"hit.clipped_cover", @"label":@"Clipped cover target", @"reachable":@YES},
        @{@"identifier":@"hit.outside_parent", @"label":@"Outside parent target", @"reachable":@NO}
    ];
}
