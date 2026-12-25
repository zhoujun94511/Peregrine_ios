#import "execution_receipt_scenarios.h"
#import "PGOperatePlayer.h"
#import "PGActionTiming.h"
#import "PGObservationTrace.h"
#import <CoreFoundation/CoreFoundation.h>
#include <math.h>

// Dynamic declarations keep the same behavioral scenarios runnable against old
// production. No receipt implementation or policy is supplied by this test.
@protocol PGReceiptFacts <NSObject>
@property (nonatomic, copy, readonly) NSString *executionID;
@property (nonatomic, readonly) BOOL injectionAttempted;
@property (nonatomic, readonly) XCUIApplicationState finalState;
@property (nonatomic, readonly) NSTimeInterval finishedAt;
@end
@protocol PGReceiptPlayerAPI <NSObject>
+ (PGOperateResult)traceOperate:(PGOperate *)operate nodes:(NSArray *)nodes
    inApp:(XCUIApplication *)application cases:(PGCaseSchedule *)cases log:(PGEventLog *)log
    timeoutMillis:(NSInteger)timeoutMillis resolveElement:(BOOL)resolveElement
    screen:(CGSize)screen policy:(PGExecutionPolicy *)policy receipt:(id __autoreleasing *)receipt;
@end

@interface PGReceiptClockPlayer : PGOperatePlayer
@end
@implementation PGReceiptClockPlayer
+ (PGActionTiming *)actionTiming
{
    return [[PGActionTiming alloc] initWithClock:^NSTimeInterval { return PGTestUptime; }];
}
@end

// Only the coordinate transport is replaced to exercise a pre-injection failure.
@interface PGReceiptCoordinateFailureApp : XCUIApplication
@end
@implementation PGReceiptCoordinateFailureApp
- (XCUICoordinate *)coordinateWithNormalizedOffset:(CGVector)offset
{
    @throw [NSException exceptionWithName:@"ReceiptCoordinateFailure" reason:@"coordinate setup failed before injection" userInfo:nil];
}
@end

// Slow post-execution boundaries use the real monotonic clock; changing the
// fake action-timing clock would hide a renewed two-second association window.
@interface PGReceiptSlowFinalStateApp : XCUIApplication
@property (nonatomic) NSTimeInterval delayStartedAt;
@property (nonatomic) NSTimeInterval delayFinishedAt;
@end
@implementation PGReceiptSlowFinalStateApp
- (XCUIApplicationState)state
{
    XCUIApplicationState state = [super state];
    // Bare-position CLICK reads start, injection ownership, then final state.
    if(PGTestStateReadCount == 3)
    {
        self.delayStartedAt = NSProcessInfo.processInfo.systemUptime;
        [NSThread sleepForTimeInterval:2.1];
        self.delayFinishedAt = NSProcessInfo.processInfo.systemUptime;
    }
    return state;
}
@end

@interface PGReceiptSlowEndLog : PGEventLog
@property (nonatomic) NSTimeInterval delayStartedAt;
@property (nonatomic) NSTimeInterval delayFinishedAt;
@end
@implementation PGReceiptSlowEndLog
- (void)recordEventType:(NSString *)type fields:(NSDictionary *)fields
{
    if([type isEqual:@"action_end"])
    {
        self.delayStartedAt = NSProcessInfo.processInfo.systemUptime;
        [NSThread sleepForTimeInterval:2.1];
        self.delayFinishedAt = NSProcessInfo.processInfo.systemUptime;
    }
    [super recordEventType:type fields:fields];
}
@end

static void Check(BOOL ok, NSString *reason)
{
    if(!ok) @throw [NSException exceptionWithName:@"ExecutionReceiptScenario" reason:reason userInfo:nil];
}
static PGOperate *Operate(NSString *act)
{
    PGOperate *operate = [PGOperate new]; operate.act = act;
    operate.rect = (PGElementRect){40, 160, 120, 44};
    if([act isEqual:@"TYPE"]) operate.text = @"receipt fixture";
    return operate;
}
static XCUIApplication *Application(void)
{
    XCUIApplication *app = [XCUIApplication new]; app.state = XCUIApplicationStateRunningForeground;
    XCUIElement *keyboard = [XCUIElement new]; keyboard.exists = YES;
    app.keyboards = [XCUIElementQuery new]; app.keyboards.allElementsBoundByIndex = @[keyboard];
    return app;
}
static NSArray *Records(NSString *path)
{
    NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
    NSMutableArray *records = [NSMutableArray array];
    for(NSString *line in [text componentsSeparatedByString:@"\n"])
    {
        if(!line.length) continue;
        id record = [NSJSONSerialization JSONObjectWithData:[line dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL];
        Check([record isKindOfClass:NSDictionary.class], @"production log must contain valid JSON objects");
        [records addObject:record];
    }
    return records;
}
static NSDictionary *Event(NSDictionary *run, NSString *type)
{
    for(NSDictionary *event in run[@"events"]) if([event[@"event_type"] isEqual:type]) return event;
    return @{};
}
static BOOL IsReceipt(id receipt)
{
    Class cls = NSClassFromString(@"PGExecutionReceipt");
    return cls != Nil && [receipt isKindOfClass:cls];
}
static NSDictionary *ExecuteUsingLog(PGOperate *operate, XCUIApplication *app, BOOL trace, BOOL legacy,
                                     PGExecutionPolicy *policy, id __autoreleasing *receipt, PGEventLog *log)
{
    NSString *directory = log.filePath.stringByDeletingLastPathComponent;
    if(trace) [log enableObservationTrace];
    PGCaseSchedule *cases = [[PGCaseSchedule alloc] initWithCases:@[@{@"timeout": @120}]];
    BOOL supported = [PGReceiptClockPlayer respondsToSelector:@selector(traceOperate:nodes:inApp:cases:log:timeoutMillis:resolveElement:screen:policy:receipt:)];
    NSTimeInterval before = NSProcessInfo.processInfo.systemUptime;
    PGOperateResult result;
    if(supported && !legacy)
        result = [(Class<PGReceiptPlayerAPI>)PGReceiptClockPlayer.class traceOperate:operate nodes:@[] inApp:app cases:cases log:log
            timeoutMillis:8000 resolveElement:NO screen:CGSizeMake(390, 844) policy:policy receipt:receipt];
    else
        result = [PGReceiptClockPlayer traceOperate:operate nodes:@[] inApp:app cases:cases log:log
            timeoutMillis:8000 resolveElement:NO screen:CGSizeMake(390, 844) policy:policy];
    NSTimeInterval after = NSProcessInfo.processInfo.systemUptime;
    [log finish];
    NSArray *events = Records(log.filePath);
    NSArray *records = trace ? Records(log.observationTrace.filePath) : @[];
    NSMutableDictionary *run = [@{@"result": @(result), @"failures": @(cases.failCount), @"events": events,
        @"trace": records, @"receipt_supported": @(supported), @"receipt": receipt && *receipt ? *receipt : NSNull.null,
        @"before": @(before), @"after": @(after), @"taps": @(PGTestTapCount), @"texts": @(PGTestTextCount),
        @"state_reads": @(PGTestStateReadCount), @"terminates": @(PGTestTerminateCount), @"launches": @(PGTestLaunchCount)} mutableCopy];
    [[NSFileManager defaultManager] removeItemAtPath:directory error:NULL];
    return run;
}
static NSDictionary *Execute(PGOperate *operate, XCUIApplication *app, BOOL trace, BOOL legacy,
                             PGExecutionPolicy *policy, id __autoreleasing *receipt)
{
    NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    PGEventLog *log = [[PGEventLog alloc] initWithDirectory:directory];
    return ExecuteUsingLog(operate, app, trace, legacy, policy, receipt, log);
}
static NSDictionary *Run(PGOperate *operate, XCUIApplication *app, id __autoreleasing *receipt)
{
    return Execute(operate, app, NO, NO, [[PGExecutionPolicy alloc] initWithAllowsRestart:YES], receipt);
}
static void Evidence(NSMutableDictionary *evidence, NSDictionary *run)
{
    for(NSString *key in @[@"result", @"failures", @"receipt_supported", @"taps", @"texts", @"state_reads", @"terminates", @"launches"])
        evidence[key] = run[key];
    evidence[@"action_start"] = Event(run, @"action_start"); evidence[@"action_end"] = Event(run, @"action_end");
    id<PGReceiptFacts> receipt = run[@"receipt"];
    evidence[@"receipt_present"] = @(IsReceipt(receipt));
    if(IsReceipt(receipt)) evidence[@"receipt"] = @{@"execution_id": receipt.executionID, @"injection_attempted": receipt.injectionAttempted ? @YES : @NO,
        @"final_state": @(receipt.finalState), @"finished_at": @(receipt.finishedAt)};
}
static void Verify(NSDictionary *run, BOOL attempted, XCUIApplicationState state)
{
    id<PGReceiptFacts> receipt = run[@"receipt"];
    Check(IsReceipt(receipt), @"player must overwrite the outparam with a new PGExecutionReceipt, including skipped/failed execution");
    Check(receipt.executionID.length > 0 && receipt.injectionAttempted == attempted && receipt.finalState == state,
        @"receipt must preserve execution identity, conservative injection fact and final state");
    Check(isfinite(receipt.finishedAt) && receipt.finishedAt >= [run[@"before"] doubleValue] && receipt.finishedAt <= [run[@"after"] doubleValue],
        @"finishedAt must use real process uptime, independent of the fake timing clock");
    NSDictionary *start = Event(run, @"action_start"), *end = Event(run, @"action_end");
    Check([start[@"execution_id"] isEqual:receipt.executionID] && [end[@"execution_id"] isEqual:receipt.executionID],
        @"action_start/action_end must carry the receipt execution_id even without observation tracing");
    id flag = end[@"injection_attempted"];
    Check([flag isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)flag) == CFBooleanGetTypeID() && [flag boolValue] == attempted,
        @"injection_attempted must be a true JSON/CFBoolean, not an integer");
}

NSArray<NSDictionary *> *PGExecutionReceiptScenarios(void)
{
    NSMutableArray *results = [NSMutableArray array];
    void (^scenario)(NSString *, void (^)(NSMutableDictionary *)) = ^(NSString *name, void (^body)(NSMutableDictionary *)) {
        PGResetTestTransport();
        NSMutableDictionary *evidence = [NSMutableDictionary dictionary];
        @try { body(evidence); [results addObject:@{@"name": name, @"passed": @YES, @"observed": evidence}]; }
        @catch(NSException *exception) { [results addObject:@{@"name": name, @"passed": @NO, @"reason": exception.reason ?: @"", @"observed": evidence}]; }
    };
    scenario(@"receipt_background_skipped_zero_attempts_overwrites_stale_output", ^(NSMutableDictionary *evidence) {
        XCUIApplication *app = Application(); app.state = XCUIApplicationStateRunningBackground;
        id receipt = [NSObject new]; NSDictionary *run = Run(Operate(@"CLICK"), app, &receipt); Evidence(evidence, run);
        Check([run[@"result"] integerValue] == PGOperateResultSkipped && PGTestTapCount == 0 && [run[@"failures"] integerValue] == 0,
            @"background denial must preserve skipped result and inject nothing");
        Verify(run, NO, XCUIApplicationStateRunningBackground);
    });
    scenario(@"receipt_click_attempted_without_trace", ^(NSMutableDictionary *evidence) {
        id receipt = nil; NSDictionary *run = Run(Operate(@"CLICK"), Application(), &receipt); Evidence(evidence, run);
        Check([run[@"result"] integerValue] == PGOperateResultSuccess && PGTestTapCount == 1, @"ordinary click still injects once");
        Verify(run, YES, XCUIApplicationStateRunningForeground);
    });
    for(NSString *boundary in @[@"final_state_query", @"action_end_handler"])
    {
        scenario([NSString stringWithFormat:@"receipt_%@_delay_does_not_renew_completion", boundary], ^(NSMutableDictionary *evidence) {
            BOOL delayState = [boundary isEqual:@"final_state_query"];
            PGReceiptSlowFinalStateApp *slowApp = [PGReceiptSlowFinalStateApp new]; slowApp.state = XCUIApplicationStateRunningForeground;
            NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
            PGEventLog *log = delayState ? [[PGEventLog alloc] initWithDirectory:directory] : [[PGReceiptSlowEndLog alloc] initWithDirectory:directory];
            id receipt = nil;
            NSDictionary *run = ExecuteUsingLog(Operate(@"CLICK"), delayState ? slowApp : Application(), NO, NO,
                [[PGExecutionPolicy alloc] initWithAllowsRestart:YES], &receipt, log);
            Evidence(evidence, run);
            NSTimeInterval delayStarted = delayState ? slowApp.delayStartedAt : [(PGReceiptSlowEndLog *)log delayStartedAt];
            NSTimeInterval delayFinished = delayState ? slowApp.delayFinishedAt : [(PGReceiptSlowEndLog *)log delayFinishedAt];
            evidence[@"delayed_boundary"] = boundary;
            evidence[@"delay_seconds"] = @(delayFinished - delayStarted);
            if(IsReceipt(receipt)) evidence[@"completion_age_seconds"] = @([run[@"after"] doubleValue] - [receipt finishedAt]);
            Check([run[@"result"] integerValue] == PGOperateResultSuccess && PGTestTapCount == 1 && PGTestStateReadCount == 3 &&
                [run[@"failures"] integerValue] == 0 && [Event(run, @"action_start")[@"app_state"] isEqual:@"running"] &&
                [Event(run, @"action_end")[@"app_state"] isEqual:@"running"],
                @"slow final observation/logging must preserve result, injection count and initial/final states without extra reads");
            Verify(run, YES, XCUIApplicationStateRunningForeground);
            Check(delayFinished - delayStarted >= 2.1, @"fixture must block the actual state-query or log boundary for at least 2.1 seconds");
            Check([receipt finishedAt] <= delayStarted && [run[@"after"] doubleValue] - [receipt finishedAt] >= 2.1,
                @"finishedAt must precede final-state queries and synchronous logging; their delay cannot renew the source association window");
        });
    }
    scenario(@"receipt_type_tap_then_background_skipped_is_partial_attempt", ^(NSMutableDictionary *evidence) {
        PGTestBackgroundOnStateRead = 3;
        id receipt = nil; NSDictionary *run = Run(Operate(@"TYPE"), Application(), &receipt); Evidence(evidence, run);
        Check([run[@"result"] integerValue] == PGOperateResultSkipped && PGTestTapCount == 1 && PGTestTextCount == 0 && PGTestStateReadCount == 4 && [run[@"failures"] integerValue] == 0,
            @"bare-pos TYPE must tap, lose foreground at its text boundary and remain skipped without typing");
        Verify(run, YES, XCUIApplicationStateRunningBackground);
    });
    scenario(@"receipt_injection_exception_retains_attempt", ^(NSMutableDictionary *evidence) {
        PGTestInjectionFailures = 1;
        id receipt = nil; NSDictionary *run = Run(Operate(@"CLICK"), Application(), &receipt); Evidence(evidence, run);
        Check([run[@"result"] integerValue] == PGOperateResultExecutionFailed && PGTestTapCount == 1 && [run[@"failures"] integerValue] == 1,
            @"injection exception remains one execution failure, with no retry");
        Verify(run, YES, XCUIApplicationStateRunningForeground);
    });
    scenario(@"receipt_final_state_read_exception_is_unknown", ^(NSMutableDictionary *evidence) {
        PGTestFailStateRead = 3;
        id receipt = nil; NSDictionary *run = Run(Operate(@"CLICK"), Application(), &receipt); Evidence(evidence, run);
        Check([run[@"result"] integerValue] == PGOperateResultExecutionFailed && PGTestTapCount == 1 && [run[@"failures"] integerValue] == 1,
            @"final state failure must preserve legacy execution-failed result");
        Verify(run, YES, XCUIApplicationStateUnknown);
    });
    scenario(@"receipt_both_injection_and_final_state_fail", ^(NSMutableDictionary *evidence) {
        PGTestInjectionFailures = 1; PGTestFailStateRead = 3;
        id receipt = nil; NSDictionary *run = Run(Operate(@"CLICK"), Application(), &receipt); Evidence(evidence, run);
        Check([Event(run, @"action_end")[@"timing"][@"failure_phase"] isEqual:@"inject_gesture"], @"final read failure must not replace the first injection failure phase");
        Verify(run, YES, XCUIApplicationStateUnknown);
    });
    scenario(@"receipt_initial_state_read_failure_has_no_attempt", ^(NSMutableDictionary *evidence) {
        PGTestFailStateRead = 1;
        id receipt = [NSObject new]; NSDictionary *run = Run(Operate(@"CLICK"), Application(), &receipt); Evidence(evidence, run);
        Check([run[@"result"] integerValue] == PGOperateResultExecutionFailed && PGTestTapCount == 0, @"unreadable initial state prevents injection");
        Verify(run, NO, XCUIApplicationStateRunningForeground);
    });
    scenario(@"receipt_coordinate_setup_is_not_injection", ^(NSMutableDictionary *evidence) {
        XCUIApplication *app = [PGReceiptCoordinateFailureApp new]; app.state = XCUIApplicationStateRunningForeground;
        id receipt = nil; NSDictionary *run = Run(Operate(@"CLICK"), app, &receipt); Evidence(evidence, run);
        Check([run[@"result"] integerValue] == PGOperateResultExecutionFailed && PGTestTapCount == 0, @"coordinate setup failure must not reach injection");
        Verify(run, NO, XCUIApplicationStateRunningForeground);
    });
    for(NSString *act in @[@"RESTART", @"START", @"TERMINATE", @"HOME", @"SCHEMA"])
    {
        scenario([@"receipt_lifecycle_or_url_attempt_" stringByAppendingString:act], ^(NSMutableDictionary *evidence) {
            PGOperate *operate = Operate(act); if([act isEqual:@"SCHEMA"]) operate.name = @"https://example.invalid/receipt";
            id receipt = nil; NSDictionary *run = Run(operate, Application(), &receipt); Evidence(evidence, run);
            Check([run[@"result"] integerValue] == PGOperateResultSuccess, @"allowed lifecycle/URL action must preserve success result");
            if([act isEqual:@"RESTART"]) Check(PGTestTerminateCount == 1 && PGTestLaunchCount == 1, @"restart lifecycle sequence must stay intact");
            Verify(run, YES, [act isEqual:@"TERMINATE"] ? XCUIApplicationStateNotRunning : XCUIApplicationStateRunningForeground);
        });
    }
    scenario(@"receipt_lifecycle_exception_is_still_attempted", ^(NSMutableDictionary *evidence) {
        PGTestLifecycleFailure = @"terminate";
        id receipt = nil; NSDictionary *run = Run(Operate(@"RESTART"), Application(), &receipt); Evidence(evidence, run);
        Check([run[@"result"] integerValue] == PGOperateResultExecutionFailed && PGTestTerminateCount == 1 && PGTestLaunchCount == 0,
            @"failed terminate must not launch or change its result");
        Verify(run, YES, XCUIApplicationStateRunningForeground);
    });
    scenario(@"receipt_unique_per_call_and_attempt_does_not_leak", ^(NSMutableDictionary *evidence) {
        XCUIApplication *app = Application(); PGOperate *operate = Operate(@"CLICK"); id receipt = nil;
        NSDictionary *first = Run(operate, app, &receipt); id previous = receipt;
        app.state = XCUIApplicationStateRunningBackground;
        NSDictionary *second = Run(operate, app, &receipt); Evidence(evidence, second);
        Check(IsReceipt(previous) && IsReceipt(receipt) && previous != receipt && ![[previous executionID] isEqual:[receipt executionID]],
            @"reusing an operate and outparam must produce a distinct immutable receipt and execution ID each time");
        Verify(first, YES, XCUIApplicationStateRunningForeground); Verify(second, NO, XCUIApplicationStateRunningBackground);
        Check([previous injectionAttempted], @"a later skipped execution cannot mutate the earlier receipt");
    });
    scenario(@"receipt_legacy_signature_and_nil_outparam_keep_behavior", ^(NSMutableDictionary *evidence) {
        PGExecutionPolicy *policy = [[PGExecutionPolicy alloc] initWithAllowsRestart:YES];
        NSDictionary *legacy = Execute(Operate(@"CLICK"), Application(), NO, YES, policy, NULL);
        NSDictionary *without = Execute(Operate(@"CLICK"), Application(), NO, NO, policy, NULL); Evidence(evidence, without);
        Check([legacy[@"result"] integerValue] == PGOperateResultSuccess && [without[@"result"] integerValue] == PGOperateResultSuccess && PGTestTapCount == 2,
            @"legacy wrapper and NULL outparam must still execute once each");
        NSString *firstID = Event(legacy, @"action_end")[@"execution_id"], *secondID = Event(without, @"action_end")[@"execution_id"];
        Check(firstID.length && secondID.length && ![firstID isEqual:secondID], @"both signatures must generate execution identity without a receipt consumer");
        Check([Event(without, @"action_end")[@"injection_attempted"] isEqual:@YES], @"nil outparam must not disable injection accounting");
    });
    scenario(@"receipt_observation_execution_id_and_strict_payload_unchanged", ^(NSMutableDictionary *evidence) {
        PGOperate *operate = Operate(@"CLICK"); NSDictionary *serialized = [PGObservationTrace fieldsForOperate:operate];
        id receipt = nil; NSDictionary *run = Execute(operate, Application(), YES, NO, [[PGExecutionPolicy alloc] initWithAllowsRestart:YES], &receipt); Evidence(evidence, run);
        NSDictionary *input = nil, *output = nil;
        for(NSDictionary *record in run[@"trace"])
        {
            if([record[@"kind"] isEqual:@"execution_input"]) input = record[@"payload"];
            if([record[@"kind"] isEqual:@"execution_result"]) output = record[@"payload"];
        }
        Check(input && output, @"enabled observation trace must still contain execution input and result");
        Check([[NSSet setWithArray:input.allKeys] isEqual:[NSSet setWithArray:@[@"execution_id", @"operate", @"frame", @"scene", @"protected", @"allows_restart", @"resolve_element", @"timeout_ms"]]] &&
            [[NSSet setWithArray:output.allKeys] isEqual:[NSSet setWithArray:@[@"execution_id", @"result", @"result_name", @"operate"]]], @"receipt must not extend the strict execution trace payload schemas");
        Check([input[@"operate"] isEqual:serialized] && [output[@"operate"] isEqual:serialized], @"receipt must not alter operation serialization");
        Verify(run, YES, XCUIApplicationStateRunningForeground);
        Check([input[@"execution_id"] isEqual:[receipt executionID]] && [output[@"execution_id"] isEqual:[receipt executionID]], @"receipt and trace must share one execution ID");
    });
    scenario(@"receipt_protected_policy_denial_has_no_attempt", ^(NSMutableDictionary *evidence) {
        PGExecutionPolicy *policy = [[PGExecutionPolicy alloc] initWithAllowsRestart:YES]; [policy holdForScene:@"paywall"];
        id receipt = [NSObject new]; NSDictionary *run = Execute(Operate(@"CLICK"), Application(), NO, NO, policy, &receipt); Evidence(evidence, run);
        Check([run[@"result"] integerValue] == PGOperateResultSkipped && PGTestTapCount == 0 && policy.protectedScene, @"receipt must preserve protected-scene denial");
        Verify(run, NO, XCUIApplicationStateRunningForeground);
    });
    return results;
}
