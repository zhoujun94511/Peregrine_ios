// Reuse the established host observation/transport boundary, without running
// the existing suite. All Gate, policy, execution and event logic is production.
#define main PGExistingExplorationScenarioMain
#include "exploration_scenarios.m"
#undef main
#import "ad_exit_scenarios.h"

int main(void)
{
    @autoreleasepool {
        NSArray *results = PGAdExitScenarios();
        puts([[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:results options:0 error:NULL]
            encoding:NSUTF8StringEncoding].UTF8String);
        for(NSDictionary *result in results) if(![result[@"passed"] boolValue]) return 1;
    }
    return 0;
}
