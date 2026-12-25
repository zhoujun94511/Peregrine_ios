// Actual PGStepScreen capture/cache; snapshot transport and image sampling are
// the same explicit boundaries as source_capture_harness.m, not a mock screen.
#define main PGUnusedSourceCaptureMain
#include "source_capture_harness.m"
#undef main

static BOOL BTBoundaryUnreported, BTBoundaryPromoted;
@interface PGSnapshotTree (PGBodyTextCaptureBoundary)
+ (NSArray *)nodesFromApplication:(XCUIApplication *)app pageName:(NSString **)page outsideApp:(BOOL *)outside navigationOnly:(BOOL *)nav bodyAvailable:(BOOL *)body exclusion:(PGElementExclusion *)exclusion bodyTextPaths:(NSArray **)paths;
@end
@implementation PGSnapshotTree (PGBodyTextCaptureBoundary)
+ (NSArray *)nodesFromApplication:(XCUIApplication *)app pageName:(NSString **)page outsideApp:(BOOL *)outside navigationOnly:(BOOL *)nav bodyAvailable:(BOOL *)body exclusion:(PGElementExclusion *)exclusion bodyTextPaths:(NSArray **)paths
{
    if(paths) *paths=nil;
    NSArray *nodes=[self nodesFromApplication:app pageName:page outsideApp:outside navigationOnly:nav bodyAvailable:body exclusion:exclusion];
    for(PGElementNode *n in nodes) n.path=@"fixture.body";
    if(paths && !BTBoundaryUnreported) *paths=nodes.count?@[@"fixture.body"]:@[];
    return nodes;
}
@end
// This boundary represents a StaticText promoted after converter ancestry was
// assigned. The real StepScreen must remove it from its qualifying path set.
@implementation PGVisualControlEvidence (PGBodyTextCaptureBoundary)
+ (NSArray *)nodes:(NSArray *)nodes gray:(NSData *)gray width:(NSInteger)width height:(NSInteger)height screenSize:(CGSize)screenSize promoted:(NSUInteger *)promoted
{
    if(promoted) *promoted=BTBoundaryPromoted?nodes.count:0;
    if(BTBoundaryPromoted) for(PGElementNode *n in nodes) {n.clickable=YES;n.interactive=YES;}
    return nodes;
}
@end
static id BTPaths(PGStepSnapshot *s)
{return [s respondsToSelector:NSSelectorFromString(@"bodyTextPaths")]?[s valueForKey:@"bodyTextPaths"]:nil;}
int main(void)
{
    @autoreleasepool {
        NSMutableArray *rows=[NSMutableArray new];BOOL passed=YES;
        for(NSString *mode in @[@"body",@"unknown",@"empty",@"interactive",@"promoted",@"throw",@"next_capture_resets"])
        {
            Reset();BTBoundaryUnreported=NO;BTBoundaryPromoted=NO;
            PGStepScreen *s=Screen();NSDictionary *frame=nil;BOOL ok=NO;
            if([mode isEqual:@"body"]) {frame=Capture(s,@"snapshot");ok=[BTPaths(s.capturedSnapshot) isEqual:@[@"fixture.body"]];}
            else if([mode isEqual:@"unknown"]) {BTBoundaryUnreported=YES;frame=Capture(s,@"snapshot");ok=BTPaths(s.capturedSnapshot)==nil;}
            else if([mode isEqual:@"empty"]) {snapshotMode=@"empty";frame=Capture(s,@"snapshot");ok=[BTPaths(s.capturedSnapshot) isEqual:@[]];}
            else if([mode isEqual:@"interactive"]) {snapshotMode=@"interactive";frame=Capture(s,@"snapshot");ok=[BTPaths(s.capturedSnapshot) isEqual:@[]];}
            else if([mode isEqual:@"promoted"]) {BTBoundaryPromoted=YES;frame=Capture(s,@"snapshot");ok=[BTPaths(s.capturedSnapshot) isEqual:@[]];}
            else if([mode isEqual:@"throw"]) {snapshotMode=@"throw";frame=Capture(s,@"snapshot");ok=BTPaths(s.capturedSnapshot)==nil && s.capturedSnapshot.failure!=nil;}
            else {
                Capture(s,@"snapshot");id before=BTPaths(s.capturedSnapshot);
                BTBoundaryUnreported=YES;frame=Capture(s,@"snapshot");ok=before!=nil && BTPaths(s.capturedSnapshot)==nil;
            }
            passed=passed && ok;
            [rows addObject:@{@"name":[@"capture_" stringByAppendingString:mode],@"passed":@(ok),@"paths":BTPaths(s.capturedSnapshot)?:NSNull.null,@"capture":frame?:@{}}];
        }
        NSData *data=[NSJSONSerialization dataWithJSONObject:@{@"passed":@(passed),@"scenarios":rows} options:0 error:NULL];
        puts([[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding].UTF8String);return passed?0:1;
    }
}
