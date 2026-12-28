// Reuse the existing host observation/transport boundary, without running its suite.
#define main PGExistingExplorationScenarioMain
#include "exploration_scenarios.m"
#undef main
#import "preparation_feedback_scenarios.h"
int main(void)
{
    @autoreleasepool {
        NSArray *results=PGPreparationFeedbackScenarios();
        puts([[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:results options:0 error:NULL]
            encoding:NSUTF8StringEncoding].UTF8String);
        for(NSDictionary *r in results) if(![r[@"passed"] boolValue]) return 1;
    }
    return 0;
}
