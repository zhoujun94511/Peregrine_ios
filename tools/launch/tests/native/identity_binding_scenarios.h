// Only public query/element transport is simulated. The production readiness,
// binder, player, permission, receipt and event logger remain in the call chain.
#import "PGTargetBinding.h"
#import "PGExecutionReceipt.h"

@interface PGIndexSlotFixture : XCUIElement
@property (nonatomic, copy) NSArray<XCUIElement *> *(^currentMatches)(void);
@property (nonatomic) NSUInteger slot;
@end
@implementation PGIndexSlotFixture
- (id<XCUIElementSnapshot>)snapshotWithError:(NSError **)error
{
    NSArray *matches = self.currentMatches();
    if(self.slot < matches.count) return [matches[self.slot] snapshotWithError:error];
    PGTestElementSnapshotCount++;
    if(error) *error = [NSError errorWithDomain:@"IndexSlotFixture" code:42 userInfo:nil];
    return nil;
}
@end


@implementation PGIdentityQueryFixture
- (NSArray<XCUIElement *> *)currentMatches
{
    NSMutableArray *result = [NSMutableArray array];
    for(XCUIElement *element in self.elements)
        if((self.fixtureType == XCUIElementTypeAny || element.elementType == self.fixtureType) &&
           (self.predicate == nil || [self.predicate evaluateWithObject:element])) [result addObject:element];
    return result;
}
- (void)didEnumerate
{
    void (^hook)(void) = self.afterEnumeration;
    self.afterEnumeration = nil;
    if(hook) hook();
}
- (NSArray<XCUIElement *> *)allElementsBoundByIndex
{
    self.indexEnumerations++;
    NSMutableArray *handles = [NSMutableArray array];
    NSUInteger count = [self currentMatches].count;
    for(NSUInteger index = 0; index < count; index++)
    {
        PGIndexSlotFixture *handle = [PGIndexSlotFixture new];
        handle.slot = index;
        __weak PGIdentityQueryFixture *weakQuery = self;
        handle.currentMatches = ^NSArray * { return [weakQuery currentMatches] ?: @[]; };
        [handles addObject:handle];
    }
    [self didEnumerate];
    return handles;
}
- (NSArray<XCUIElement *> *)allElementsBoundByAccessibilityElement
{
    self.identityEnumerations++;
    NSArray *handles = [[self currentMatches] copy];
    [self didEnumerate];
    return handles;
}
- (NSUInteger)count { return [self currentMatches].count; }
- (XCUIElementQuery *)matchingIdentifier:(NSString *)identifier
{
    return [self matchingPredicate:[NSPredicate predicateWithFormat:@"identifier == %@", identifier]];
}
- (XCUIElementQuery *)matchingPredicate:(NSPredicate *)predicate
{
    self.predicate = self.predicate ? [NSCompoundPredicate andPredicateWithSubpredicates:@[self.predicate, predicate]] : predicate;
    return self;
}
@end


@implementation PGIdentityApplicationFixture
- (XCUIElementQuery *)descendantsMatchingType:(XCUIElementType)type
{
    PGTestQueryCount++;
    PGTestUptime += PGTestQueryMillis / 1000.0;
    self.queryFixture.fixtureType = type;
    return self.queryFixture;
}
@end

@interface PGIdentityLogFixture : PGEventLog
@property (nonatomic, weak) PGIdentityApplicationFixture *application;
@end
@implementation PGIdentityLogFixture
- (void)recordEventType:(NSString *)type fields:(NSDictionary *)fields
{
    [super recordEventType:type fields:fields];
    if(self.application.backgroundOnBindingLog && [type isEqual:@"target_binding"])
        self.application.state = XCUIApplicationStateRunningBackground;
}
@end


@implementation PGErrorBindingFixture
- (id<XCUIElementSnapshot>)snapshotWithError:(NSError **)error
{
    id<XCUIElementSnapshot> snapshot = [super snapshotWithError:error];
    if(self.failAfterRead > 0 && self.snapshotReads >= self.failAfterRead)
    {
        BOOL once = self.failOnce;
        if(once) self.failAfterRead = 0;
        self.failOnce = NO;
        // Arbitrary non-JSON userInfo must never be copied into an event.
        NSString *domain = (once || self.knownError) ? @"com.apple.dt.xctest.automation-support.error" : @"LateSnapshotFixture";
        NSInteger code = (once || self.knownError) ? 8 : 73;
        if(error) *error = [NSError errorWithDomain:domain code:code userInfo:@{@"opaque": [NSObject new]}];
        return self.includeSnapshotOnError ? snapshot : nil;
    }
    return snapshot;
}
@end

static NSDictionary *IdentityTrace(PGOperate *op, NSArray *nodes, PGIdentityApplicationFixture *app, PGExecutionPolicy *policy)
{
    NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    PGIdentityLogFixture *log = [[PGIdentityLogFixture alloc] initWithDirectory:directory];
    log.application = app;
    PGExecutionReceipt *receipt = nil;
    PGOperateResult result = [PGClockOperatePlayer traceOperate:op nodes:nodes inApp:app cases:nil log:log timeoutMillis:8000
        resolveElement:YES screen:CGSizeMake(390, 844) policy:policy receipt:&receipt];
    [log finish];
    NSMutableArray *events = [NSMutableArray array];
    NSString *lines = [NSString stringWithContentsOfFile:log.filePath encoding:NSUTF8StringEncoding error:NULL];
    for(NSString *line in [lines componentsSeparatedByString:@"\n"])
        if(line.length) [events addObject:[NSJSONSerialization JSONObjectWithData:[line dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL]];
    [[NSFileManager defaultManager] removeItemAtPath:directory error:NULL];
    return @{@"result": @(result), @"events": events, @"injection_attempted": @(receipt.injectionAttempted),
        @"execution_id": receipt.executionID ?: @"", @"queries": @(PGTestQueryCount),
        @"snapshots": @(PGTestElementSnapshotCount), @"taps": @(PGTestTapCount),
        @"index_enumerations": @(app.queryFixture.indexEnumerations),
        @"identity_enumerations": @(app.queryFixture.identityEnumerations)};
}

static NSArray *PGIdentityBindingScenarios(void)
{
    NSMutableArray *results = [NSMutableArray array];
    NSArray *modes = @[@"membership_label_change", @"insertion_before_target", @"unchanged",
        @"target_disappeared", @"target_identity_changed", @"unreadable_candidate", @"snapshot_error",
        @"snapshot_exception", @"ambiguous_geometry", @"final_snapshot_missing", @"final_geometry_changed",
        @"final_identity_changed", @"background_during_query", @"query_exception", @"candidate_budget",
        @"late_candidate_error", @"late_candidate_snapshot_and_error", @"final_snapshot_and_error",
        @"background_on_binding_log", @"slow_query", @"transient_candidate_snapshot", @"transient_final_snapshot", @"persistent_known_snapshot"];
    for(NSString *mode in modes)
    {
        PGResetTestTransport();
        NSMutableDictionary *row = [@{@"name": [@"identity_binding_" stringByAppendingString:mode]} mutableCopy];
        @try
        {
            PGElementRect rect = {40, 100, 120, 60}; CGRect frame = CGRectMake(40, 100, 120, 60);
            PGElementNode *source = Node(@"Button", @"", @"Open", rect);
            PGOperate *op = [PGOperate clickOnNode:source];
            PGTargetReadiness *readiness = [PGTargetReadiness new];
            Require([readiness prepareOperate:op sourceNodes:@[source] observedNodes:@[source] activity:@"Generic.Binding" readable:YES now:10] == PGTargetReadinessWait &&
                [readiness prepareOperate:op sourceNodes:@[source] observedNodes:@[source] activity:@"Generic.Binding" readable:YES now:10.1] == PGTargetReadinessReady,
                @"Real readiness must pass before the simulated query changes");
            PGErrorBindingFixture *target = [PGErrorBindingFixture new];
            target.elementType = XCUIElementTypeButton; target.identifier = @""; target.label = @"Open";
            target.exists = YES; target.frame = frame;
            PGErrorBindingFixture *decoy = [PGErrorBindingFixture new];
            decoy.elementType = XCUIElementTypeButton; decoy.identifier = @""; decoy.label = @"Open";
            decoy.exists = YES; decoy.frame = CGRectMake(40, 400, 120, 60);
            PGIdentityApplicationFixture *app = [PGIdentityApplicationFixture new];
            app.state = XCUIApplicationStateRunningForeground; app.queryFixture = [PGIdentityQueryFixture new];
            PGIdentityQueryFixture *query = app.queryFixture;
            query.elements = @[target, decoy];
            if([mode isEqual:@"membership_label_change"]) query.afterEnumeration = ^{ decoy.label = @"Other"; };
            if([mode isEqual:@"insertion_before_target"])
            { query.elements = @[target]; query.afterEnumeration = ^{ query.elements = @[decoy, target]; }; }
            if([mode isEqual:@"target_disappeared"]) query.afterEnumeration = ^{ target.exists = NO; };
            if([mode isEqual:@"target_identity_changed"]) query.afterEnumeration = ^{ target.label = @"Delete"; };
            if([mode isEqual:@"unreadable_candidate"]) query.afterEnumeration = ^{ decoy.exists = NO; };
            if([mode isEqual:@"snapshot_error"]) PGTestElementSnapshotFailures = 1;
            if([mode isEqual:@"snapshot_exception"]) PGTestElementSnapshotExceptions = 1;
            if([mode hasPrefix:@"late_candidate_"])
            { decoy.failAfterRead = 1; decoy.includeSnapshotOnError = [mode hasSuffix:@"snapshot_and_error"]; }
            if([mode isEqual:@"final_snapshot_and_error"])
            { target.failAfterRead = 2; target.includeSnapshotOnError = YES; }
            if([mode isEqual:@"transient_candidate_snapshot"])
            { target.failAfterRead = 1; target.failOnce = YES; }
            if([mode isEqual:@"transient_final_snapshot"])
            { target.failAfterRead = 2; target.failOnce = YES; }
            if([mode isEqual:@"persistent_known_snapshot"])
            { target.failAfterRead = 1; target.knownError = YES; }
            if([mode isEqual:@"ambiguous_geometry"]) decoy.frame = CGRectMake(45, 100, 120, 60);
            if([mode hasPrefix:@"final_"])
                decoy.snapshotHook = ^{
                    if([mode isEqual:@"final_snapshot_missing"]) target.exists = NO;
                    if([mode isEqual:@"final_geometry_changed"]) target.frame = CGRectMake(240, 500, 120, 60);
                    if([mode isEqual:@"final_identity_changed"]) target.label = @"Other";
                };
            if([mode isEqual:@"background_during_query"]) query.afterEnumeration = ^{ app.state = XCUIApplicationStateRunningBackground; };
            if([mode isEqual:@"background_on_binding_log"]) app.backgroundOnBindingLog = YES;
            if([mode isEqual:@"slow_query"]) PGTestQueryMillis = 2500;
            if([mode isEqual:@"query_exception"]) query.afterEnumeration = ^{
                @throw [NSException exceptionWithName:@"QueryFixtureFailure" reason:@"private fixture description" userInfo:nil];
            };
            if([mode isEqual:@"candidate_budget"])
            { NSMutableArray *many = [NSMutableArray array]; for(NSUInteger i=0;i<25;i++) [many addObject:target]; query.elements = many; }
            NSDictionary *trace = IdentityTrace(op, @[source], app, [[PGExecutionPolicy alloc] initWithAllowsRestart:NO]);
            row[@"evidence"] = trace;
            BOOL succeeds = [@[@"unchanged", @"slow_query", @"transient_candidate_snapshot", @"transient_final_snapshot", @"persistent_known_snapshot"] containsObject:mode];
            if([mode isEqual:@"persistent_known_snapshot"])
            {
                Require([trace[@"result"] integerValue] == PGOperateResultSuccess && [trace[@"taps"] integerValue] == 1 &&
                    [Event(trace, @"coordinate_fallback")[@"reason"] isEqual:@"known_snapshot_transport"],
                    @"a bounded known transport miss may use the guarded source coordinate once");
            }
            else if(succeeds) BindingAccept(trace, frame); else BindingReject(trace);
            NSDictionary *binding = Event(trace, @"target_binding");
            if([mode isEqual:@"membership_label_change"] || [mode isEqual:@"insertion_before_target"])
                Require([binding[@"reason"] isEqual:@"query_membership_changed"] && [binding[@"binding_stage"] isEqual:@"final_query"] &&
                    [binding[@"final_candidates"] integerValue] != [binding[@"candidates"] integerValue],
                    @"A changed semantic result set cancels before the next full observation, even when a retained target remains valid");
            Require([trace[@"queries"] integerValue] == 1, @"No retry may reuse an earlier gate admission");
            NSUInteger expectedEnumerations = [@[@"transient_candidate_snapshot", @"transient_final_snapshot", @"persistent_known_snapshot"] containsObject:mode] ? 2 : 1;
            Require([trace[@"index_enumerations"] integerValue] == 0 && [trace[@"identity_enumerations"] integerValue] == expectedEnumerations,
                @"The production binder must request object-bound handles and rebuild the public query only for the bounded transport retry");
            Require([binding[@"binding_method"] isEqual:@"accessibility_element"] && [binding[@"binding_stage"] length] > 0 && binding[@"snapshot_reads"] != nil,
                @"Actual events must expose binding method, read stage and snapshot count");
            if([mode isEqual:@"snapshot_error"])
                Require([binding[@"error_domain"] isEqual:@"PGTestTransport"] && [binding[@"error_code"] integerValue] == 1 &&
                    [binding[@"binding_stage"] isEqual:@"candidate_snapshot"] && [binding[@"candidate_index"] integerValue] == 0,
                    @"Candidate transport error must keep its domain, code and phase");
            if([mode isEqual:@"final_snapshot_missing"])
                Require([binding[@"binding_stage"] isEqual:@"final_snapshot"] && [binding[@"candidate_index"] integerValue] == 0 &&
                    [binding[@"snapshot_reads"] integerValue] == 3, @"Final selected-target failure must not be confused with initial candidate reads");
            if([mode hasPrefix:@"late_candidate_"] || [mode isEqual:@"final_snapshot_and_error"])
                Require([binding[@"error_domain"] isEqual:@"LateSnapshotFixture"] && [binding[@"error_code"] integerValue] == 73 &&
                    [trace[@"result"] integerValue] == PGOperateResultTargetNotFound &&
                    [binding[@"candidate_index"] integerValue] == ([mode hasPrefix:@"late_candidate_"] ? 1 : 0),
                    @"Late/error-plus-snapshot reads must reject and retain their exact phase/index without serializing userInfo");
            if([mode isEqual:@"query_exception"])
                Require([binding[@"exception_name"] isEqual:@"QueryFixtureFailure"] &&
                    ![binding.description containsString:@"private fixture description"], @"Diagnostics keep exception identity without copying its arbitrary message");
            if([mode isEqual:@"candidate_budget"])
                Require([binding[@"snapshot_reads"] integerValue] == 0 && [binding[@"candidates"] integerValue] == 25,
                    @"An oversized complete result set cannot be truncated or scanned");
            if([mode isEqual:@"slow_query"])
                Require([Event(trace,@"action_end")[@"timing"][@"phases_ms"][@"resolve_element"] integerValue] >= 2500,
                    @"Synchronous public query latency must remain visible, not presented as a hard timeout");
            if([mode hasPrefix:@"transient_"])
                Require([binding[@"reason"] isEqual:@"verified"] && [binding[@"snapshot_retries"] integerValue] == 1 &&
                    [trace[@"injection_attempted"] boolValue] && [trace[@"taps"] integerValue] == 1,
                    @"A single known XCTest transport miss may recover only after a fresh snapshot and still requires final binding before injection");
            if([mode isEqual:@"persistent_known_snapshot"])
                Require([binding[@"reason"] isEqual:@"snapshot_unavailable"] && [binding[@"snapshot_retries"] integerValue] == 1 &&
                    [trace[@"injection_attempted"] boolValue],
                    @"A persistent known transport failure gets one retry, then one guarded coordinate recovery");
            Require([[trace[@"events"] filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"event_type == 'action_start'"]] count] == 1 &&
                [[trace[@"events"] filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"event_type == 'action_end'"]] count] == 1,
                @"One public binding attempt must keep exactly one real action start and terminal");
            if(!succeeds) Require(![trace[@"injection_attempted"] boolValue], @"Rejection has a truthful no-injection receipt");
            row[@"passed"] = @YES;
        }
        @catch(NSException *exception) { row[@"passed"] = @NO; row[@"reason"] = exception.reason ?: exception.name; }
        [results addObject:row];
    }
    return results;
}
