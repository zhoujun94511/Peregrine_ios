// Real Player/binding/guard; deterministic clock and synthetic public AX only.
// No sleep, device, animation, or assertion of hard XCTest-call cancellation.
@interface PGBudgetQuery : PGIdentityQueryFixture
@property (nonatomic, copy) NSString *slowKind;
@property (nonatomic) NSUInteger filterCalls;
@end
@implementation PGBudgetQuery
- (XCUIElementQuery *)matchingPredicate:(NSPredicate *)predicate
{
    self.filterCalls++;
    XCUIElementQuery *result=[super matchingPredicate:predicate];
    if([self.slowKind isEqual:@"filter"]) { self.slowKind=nil;PGTestUptime+=4.001; }
    return result;
}
- (NSUInteger)count
{
    NSUInteger count=[super count];
    if([self.slowKind isEqual:@"membership"]) {self.slowKind=nil;PGTestUptime+=4.001;}
    return count;
}
@end
@interface PGBudgetApplication : PGIdentityApplicationFixture
@property (nonatomic) BOOL bound;
@property (nonatomic) BOOL slowFinalState;
@property (nonatomic) BOOL slowCoordinate;
@end
@implementation PGBudgetApplication
- (XCUICoordinate *)coordinateWithNormalizedOffset:(CGVector)offset
{
    XCUICoordinate *coordinate=[super coordinateWithNormalizedOffset:offset];
    if(self.slowCoordinate) {self.slowCoordinate=NO;PGTestUptime+=4.001;}
    return coordinate;
}
- (XCUIApplicationState)state
{
    XCUIApplicationState state = [super state];
    if(self.bound && self.slowFinalState) {self.slowFinalState=NO;PGTestUptime+=4.001;}
    return state;
}
@end
@interface PGBudgetLog : PGEventLog
@property (nonatomic, weak) PGBudgetApplication *app;
@property (nonatomic, copy) NSString *slowKind;
@end
@implementation PGBudgetLog
- (void)recordEventType:(NSString *)type fields:(NSDictionary *)fields
{
    [super recordEventType:type fields:fields];
    if([type isEqual:@"target_binding"]) self.app.bound=YES;
    if(([self.slowKind isEqual:@"binding_log"] && [type isEqual:@"target_binding"]) ||
       ([self.slowKind isEqual:@"phase_log"] && [type isEqual:@"action_phase"] && [fields[@"phase"] isEqual:@"inject_gesture"]))
    {self.slowKind=nil;PGTestUptime+=4.001;}
}
@end
static NSArray *PGBindingBudgetScenarios(void)
{
    NSMutableArray *results=[NSMutableArray array];
    for(NSString *mode in @[@"fast",@"query",@"enumeration",@"candidate",@"final",@"retry",@"cumulative",@"binding_log",@"phase_log",@"final_state",@"custom_under",@"custom_over",@"exact",@"filter",@"membership",@"coordinate",@"blocked_call"])
    {
        PGResetTestTransport();NSString *directory=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        PGBudgetLog *log=[[PGBudgetLog alloc] initWithDirectory:directory];
        NSMutableDictionary *row=[@{@"name":[@"binding_budget_" stringByAppendingString:mode]} mutableCopy];
        @try {
            PGElementNode *node=Node(@"Button",@"generic-open",@"Open",(PGElementRect){40,100,120,60});
            PGBudgetApplication *app=[PGBudgetApplication new];app.state=XCUIApplicationStateRunningForeground;
            PGBudgetQuery *query=[PGBudgetQuery new];app.queryFixture=query;log.app=app;
            query.slowKind=mode;app.slowCoordinate=[mode isEqual:@"coordinate"];
            PGErrorBindingFixture *target=BQElement(node,node.identifier,node.label);
            app.queryFixture.elements=@[target];
            if([mode isEqual:@"query"]) PGTestQueryMillis=4001;
            if([mode isEqual:@"enumeration"]) app.queryFixture.afterEnumeration=^{PGTestUptime+=4.001;};
            if([mode isEqual:@"retry"]) {target.failAfterRead=1;target.failOnce=YES;}
            __weak PGErrorBindingFixture *weakTarget=target;
            target.snapshotHook=^{
                NSUInteger read=weakTarget.snapshotReads;
                if(([mode isEqual:@"candidate"] || [mode isEqual:@"retry"]) && read==1) PGTestUptime+=4.001;
                if([mode isEqual:@"final"] && read==2) PGTestUptime+=4.001;
                if([mode isEqual:@"cumulative"]) PGTestUptime+=2.1;
                if([mode isEqual:@"exact"] && read==1) PGTestUptime+=4.0;
                if([mode isEqual:@"blocked_call"] && read==1) PGTestUptime+=9.0;
                if([mode isEqual:@"custom_under"] && read==1) PGTestUptime+=.999;
                if([mode isEqual:@"custom_over"] && read==1) PGTestUptime+=1.001;
            };
            if([mode hasSuffix:@"log"]) log.slowKind=mode;
            app.slowFinalState=[mode isEqual:@"final_state"];
            PGOperate *op=[PGOperate clickOnNode:node];PGExecutionReceipt *receipt=nil;
            NSInteger timeout=[mode hasPrefix:@"custom_"]?2000:8000;
            PGOperateResult result=[PGClockOperatePlayer traceOperate:op nodes:@[node] inApp:app cases:nil log:log timeoutMillis:timeout
                resolveElement:YES screen:CGSizeMake(390,844) policy:[[PGExecutionPolicy alloc] initWithAllowsRestart:YES] receipt:&receipt];
            BOOL positive=[@[@"fast",@"custom_under"] containsObject:mode];
            if(positive) Require(result==PGOperateResultSuccess && receipt.injectionAttempted && PGTestTapCount==1 && target.snapshotReads==2,
                @"Budget must retain the candidate and final snapshot checks on a normal successful action");
            else {
                Require(result==PGOperateResultTargetNotFound && !receipt.injectionAttempted && PGTestTapCount==0 && !receipt.bindingRetryable,
                    @"Expired preparation must stop subsequent injection without coordinate fallback or transport reobserve");
                if([@[@"candidate",@"retry",@"custom_over",@"exact",@"blocked_call"] containsObject:mode])
                    Require(target.snapshotReads==1 && app.queryFixture.identityEnumerations==1,@"Expired candidate must not trigger final read or another enumeration");
                if([@[@"query",@"enumeration",@"filter"] containsObject:mode]) Require(target.snapshotReads==0,@"An expired query must not start candidate snapshot reads");
            }
            row[@"passed"]=@YES;row[@"snapshot_reads"]=@(target.snapshotReads);row[@"enumerations"]=@(app.queryFixture.identityEnumerations);
            row[@"injections"]=@(PGTestTapCount);
            if([mode isEqual:@"filter"]) Require(query.filterCalls==1,@"Expired identity filter must not start the label filter");
            if([mode isEqual:@"membership"]) Require(target.snapshotReads==1,@"Expired membership check must not start the final snapshot");
        } @catch(NSException *e) {row[@"passed"]=@NO;row[@"reason"]=e.reason ?: e.name;}
        [log finish];
        NSString *text=[NSString stringWithContentsOfFile:log.filePath encoding:NSUTF8StringEncoding error:NULL];
        NSMutableArray *events=[NSMutableArray array];
        for(NSString *line in [text componentsSeparatedByString:@"\n"]) if(line.length)
            [events addObject:[NSJSONSerialization JSONObjectWithData:[line dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL]];
        if([mode isEqual:@"blocked_call"] && [row[@"passed"] boolValue]) {
            NSUInteger timeouts=0; for(NSDictionary *event in events) if([event[@"event_type"] isEqual:@"action_timeout"]) timeouts++;
            if(timeouts!=1) {row[@"passed"]=@NO;row[@"reason"]=@"A slow uninterruptible call must retain the actual timeout anomaly";}
        }
        row[@"events"]=events;[results addObject:row];[[NSFileManager defaultManager] removeItemAtPath:directory error:NULL];
    }
    return results;
}
