#import "PGObservationAdmission.h"
#import "PGStepScreen.h"
#import "PGTreeIntegrity.h"
#import "PGExecutionPolicy.h"
#import "PGEventLog.h"

@implementation PGObservationAdmission
+ (BOOL)admitScreen:(PGStepScreen *)screen policy:(PGExecutionPolicy *)policy
{
    [policy observeTreeIntegrity:screen.treeIntegrity];
    PGTreeIntegrity *integrity=policy.treeIntegrity;
    if(integrity==nil || integrity.isValid) return YES;
    [policy holdForScene:@"source_tree_invalid"];
    [screen discardTreeCache];
    [screen.eventLog recordEventType:@"observation_rejected" fields:@{
        @"reason":@"source_tree_invalid",@"observation_id":screen.observationID?:@"",
        @"source":screen.source?:@"unknown",@"tree_integrity":[integrity fields]}];
    return NO;
}
@end
