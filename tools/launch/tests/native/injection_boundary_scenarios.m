#import "injection_boundary_scenarios.h"
#import "PGOperatePlayer.h"
#import "PGActionTiming.h"
#import "PGOverlayGate.h"
#import "PGRecoveryLedger.h"
#import <CoreFoundation/CoreFoundation.h>
#include <math.h>

// Only the diagnostic clock, XCTest transport and synchronous log hook are
// fixtures. PGOperatePlayer, PGCommandPlayer, binding, policy, receipt and log
// serialization are production implementations, including on the frozen runtime.
@interface PGIBClockPlayer : PGOperatePlayer
@end
@implementation PGIBClockPlayer
+ (PGActionTiming *)actionTiming
{
    return [[PGActionTiming alloc] initWithClock:^NSTimeInterval { return PGTestUptime; }];
}
@end

@interface PGIBApplication : XCUIApplication
@property (nonatomic, strong) NSMutableArray<NSDictionary *> *timeline;
@property (nonatomic) XCUIApplicationState fixtureState;
@property (nonatomic) NSInteger normalizedCalls;
@property (nonatomic) NSInteger offsetCalls;
@property (nonatomic) NSInteger transportCalls;
@property (nonatomic) NSInteger backgroundNormalizedCall;
@property (nonatomic) NSInteger backgroundOffsetCall;
@property (nonatomic) NSInteger backgroundAfterTransport;
@property (nonatomic) NSInteger throwNormalizedCall;
@property (nonatomic) NSInteger throwOffsetCall;
@property (nonatomic) NSInteger switches;
@property (nonatomic) NSInteger openURLCalls;
@property (nonatomic, strong) NSMutableArray<NSString *> *openedURLs;
- (void)note:(NSString *)kind fields:(NSDictionary *)fields;
- (void)backgroundAt:(NSString *)site;
@end

@interface PGIBCoordinate : XCUICoordinate
@property (nonatomic, strong) XCUICoordinate *transport;
@property (nonatomic, weak) PGIBApplication *application;
@end

@implementation PGIBApplication
- (instancetype)init
{
    self = [super init];
    if(self)
    {
        _timeline = [NSMutableArray array];
        _openedURLs = [NSMutableArray array];
        self.state = XCUIApplicationStateRunningForeground;
        XCUIElement *keyboard = [XCUIElement new]; keyboard.exists = YES;
        self.keyboards = [XCUIElementQuery new]; self.keyboards.allElementsBoundByIndex = @[keyboard];
    }
    return self;
}
- (void)setState:(XCUIApplicationState)state
{
    [super setState:state];
    _fixtureState = state;
}
- (XCUIApplicationState)state
{
    XCUIApplicationState state = [super state];
    [self note:@"state_read" fields:@{@"state": @(state)}];
    return state;
}
- (void)note:(NSString *)kind fields:(NSDictionary *)fields
{
    NSMutableDictionary *entry = [@{@"kind": kind, @"virtual_uptime": @(PGTestUptime)} mutableCopy];
    [entry addEntriesFromDictionary:fields ?: @{}];
    [self.timeline addObject:entry];
}
- (void)backgroundAt:(NSString *)site
{
    self.switches++;
    self.state = XCUIApplicationStateRunningBackground;
    [self note:@"background" fields:@{@"site": site, @"transport_calls": @(self.transportCalls)}];
}
- (XCUICoordinate *)coordinateWithNormalizedOffset:(CGVector)offset
{
    self.normalizedCalls++;
    [self note:@"coordinate_normalized" fields:@{@"call": @(self.normalizedCalls)}];
    if(self.normalizedCalls == self.throwNormalizedCall)
        @throw [NSException exceptionWithName:@"PGIBPreparationFailure" reason:@"normalized coordinate preparation failed" userInfo:nil];
    XCUICoordinate *transport = [super coordinateWithNormalizedOffset:offset];
    if(self.normalizedCalls == self.backgroundNormalizedCall) [self backgroundAt:@"coordinateWithNormalizedOffset"];
    PGIBCoordinate *coordinate = [PGIBCoordinate new]; coordinate.transport = transport; coordinate.application = self;
    return coordinate;
}
- (void)typeText:(NSString *)text
{
    [self note:@"text_enter" fields:@{@"state": @(self.fixtureState), @"text": text ?: @""}];
    [super typeText:text];
    [self note:@"text_return" fields:@{@"texts": @(PGTestTextCount)}];
}
- (void)openURL:(NSURL *)url
{
    self.openURLCalls++;
    [self.openedURLs addObject:url.absoluteString ?: @""];
    [self note:@"open_url_enter" fields:@{@"state": @(self.fixtureState), @"url": url.absoluteString ?: @""}];
    [super openURL:url];
    [self note:@"open_url_return" fields:@{@"calls": @(self.openURLCalls)}];
}
- (void)terminate
{
    [self note:@"terminate_enter" fields:@{@"calls_before": @(PGTestTerminateCount)}];
    @try { [super terminate]; }
    @finally { [self note:@"terminate_exit" fields:@{@"calls": @(PGTestTerminateCount)}]; }
}
- (void)launch
{
    [self note:@"launch_enter" fields:@{@"calls_before": @(PGTestLaunchCount)}];
    @try { [super launch]; }
    @finally { [self note:@"launch_exit" fields:@{@"calls": @(PGTestLaunchCount)}]; }
}
@end

@implementation PGIBCoordinate
- (XCUICoordinate *)coordinateWithOffset:(CGVector)offset
{
    PGIBApplication *app = self.application;
    app.offsetCalls++;
    [app note:@"coordinate_offset" fields:@{@"call": @(app.offsetCalls), @"offset": @[@(offset.dx), @(offset.dy)]}];
    if(app.offsetCalls == app.throwOffsetCall)
        @throw [NSException exceptionWithName:@"PGIBPreparationFailure" reason:@"point coordinate preparation failed" userInfo:nil];
    XCUICoordinate *transport = [self.transport coordinateWithOffset:offset];
    if(app.offsetCalls == app.backgroundOffsetCall) [app backgroundAt:@"coordinateWithOffset"];
    PGIBCoordinate *coordinate = [PGIBCoordinate new]; coordinate.transport = transport; coordinate.application = app;
    return coordinate;
}
- (void)send:(NSString *)kind block:(void (^)(void))block
{
    PGIBApplication *app = self.application;
    app.transportCalls++;
    [app note:@"gesture_enter" fields:@{@"gesture": kind, @"call": @(app.transportCalls), @"state": @(app.fixtureState)}];
    @try { block(); }
    @finally
    {
        [app note:@"gesture_return" fields:@{@"call": @(app.transportCalls), @"transport_count": @(PGTestTapCount)}];
        if(app.transportCalls == app.backgroundAfterTransport) [app backgroundAt:@"after_gesture_transport"];
    }
}
- (void)tap { [self send:@"tap" block:^{ [self.transport tap]; }]; }
- (void)doubleTap { [self send:@"double_tap" block:^{ [self.transport doubleTap]; }]; }
- (void)pressForDuration:(NSTimeInterval)duration
{
    [self send:@"press" block:^{ [self.transport pressForDuration:duration]; }];
}
- (void)pressForDuration:(NSTimeInterval)duration thenDragToCoordinate:(XCUICoordinate *)other
{
    XCUICoordinate *target = [other isKindOfClass:PGIBCoordinate.class] ? [(PGIBCoordinate *)other transport] : other;
    [self send:@"drag" block:^{ [self.transport pressForDuration:duration thenDragToCoordinate:target]; }];
}
- (void)pressForDuration:(NSTimeInterval)duration thenDragToCoordinate:(XCUICoordinate *)other
           withVelocity:(XCUIGestureVelocity)velocity thenHoldForDuration:(NSTimeInterval)holdDuration
{
    XCUICoordinate *target = [other isKindOfClass:PGIBCoordinate.class] ? [(PGIBCoordinate *)other transport] : other;
    [self send:@"drag" block:^{ [self.transport pressForDuration:duration thenDragToCoordinate:target
        withVelocity:velocity thenHoldForDuration:holdDuration]; }];
}
@end

@interface PGIBEventLog : PGEventLog
@property (nonatomic, strong) PGIBApplication *application;
@property (nonatomic, copy) NSString *backgroundPhase;
@property (nonatomic) NSInteger backgroundOccurrence;
@property (nonatomic) NSInteger matchingPhases;
@property (nonatomic) NSInteger hookCalls;
@property (nonatomic, copy) NSString *faultEventType;
@property (nonatomic, copy) NSString *faultPhase;
@property (nonatomic) NSTimeInterval faultDelay;
@property (nonatomic) NSInteger faultCalls;
@end
@implementation PGIBEventLog
- (void)recordEventType:(NSString *)type fields:(NSDictionary *)fields
{
    // Persist the unmodified source event before the synchronous callback runs.
    [super recordEventType:type fields:fields];
    if([type isEqual:@"app_restart"])
        [self.application note:@"restart_log" fields:@{@"phase": fields[@"phase"] ?: @"",
            @"terminates": @(PGTestTerminateCount), @"launches": @(PGTestLaunchCount)}];
    if([type isEqual:@"action_phase"])
    {
        [self.application note:@"phase_log" fields:@{@"phase": fields[@"phase"] ?: @""}];
        if([fields[@"phase"] isEqual:self.backgroundPhase])
        {
            self.matchingPhases++;
            if(self.matchingPhases == self.backgroundOccurrence)
            {
                self.hookCalls++;
                [self.application backgroundAt:[@"log:" stringByAppendingString:self.backgroundPhase]];
            }
        }
    }
    // A nil faultPhase selects the FIRST source event of that type. Restart's
    // first diagnostic is preparing now and attempt on older production; never
    // wait for the new post-terminate attempt event before throwing this fault.
    if(self.faultCalls == 0 && [type isEqual:self.faultEventType] &&
        (self.faultPhase == nil || [fields[@"phase"] isEqual:self.faultPhase]))
    {
        self.faultCalls++;
        NSTimeInterval before = PGTestUptime;
        PGTestUptime += self.faultDelay;
        [self.application note:@"log_exception" fields:@{@"event_type": type, @"phase": fields[@"phase"],
            @"before_uptime": @(before), @"delay_ms": @((NSInteger)llround(self.faultDelay * 1000.0))}];
        @throw [NSException exceptionWithName:@"PGIBLogFailure"
            reason:@"synchronous source log hook failed before the device API" userInfo:nil];
    }
}
@end

static void PGIBCheck(BOOL condition, NSString *reason)
{
    if(!condition) @throw [NSException exceptionWithName:@"InjectionBoundaryScenario" reason:reason userInfo:nil];
}
static PGOperate *PGIBOperate(NSString *act)
{
    PGOperate *operate = [PGOperate new]; operate.act = act;
    operate.actionID = @"injection-boundary-action"; operate.stateID = @"injection-boundary-state";
    operate.rect = (PGElementRect){40, 160, 120, 44};
    if([act isEqual:@"TYPE"]) operate.text = @"boundary fixture";
    return operate;
}
static PGOperate *PGIBPath(void)
{
    // PATH is a real SWIPE command with four points, hence three transports.
    PGOperate *operate = PGIBOperate(@"SWIPE");
    operate.path = @[@{@"x": @40, @"y": @200}, @{@"x": @90, @"y": @260},
                     @{@"x": @140, @"y": @320}, @{@"x": @190, @"y": @380}];
    return operate;
}
static NSArray<PGElementNode *> *PGIBBoundTarget(PGOperate *operate)
{
    PGElementNode *node = [PGElementNode new]; node.type = @"Button";
    node.identifier = @"boundary.safe"; node.label = @"Open"; node.value = @"";
    node.rect = operate.rect; node.visible = YES; node.interactive = YES; node.clickable = YES; node.children = @[];
    operate.queryIdentifier = node.identifier;
    XCUIElement *element = [XCUIElement new]; element.exists = YES; element.enabled = YES;
    element.elementType = XCUIElementTypeButton; element.identifier = node.identifier; element.label = node.label;
    element.frame = CGRectMake(node.rect.left, node.rect.top, node.rect.width, node.rect.height);
    PGTestElements = @[element];
    return @[node];
}
static PGExecutionPolicy *PGIBPolicy(void)
{
    return [[PGExecutionPolicy alloc] initWithAllowsRestart:YES];
}
static PGExecutionPolicy *PGIBCancelPolicy(PGOperate *cancel)
{
    cancel.text = @"Cancel";
    PGOverlayDecision *decision = [PGOverlayDecision new];
    decision.action = PGOverlayActionOperate; decision.operate = cancel;
    PGExecutionPolicy *policy = PGIBPolicy(); [policy observeDecision:decision scene:@"outside"];
    return policy;
}
static NSArray<NSDictionary *> *PGIBEvents(NSString *source)
{
    NSMutableArray *events = [NSMutableArray array];
    for(NSString *line in [source componentsSeparatedByString:@"\n"])
    {
        if(!line.length) continue;
        id event = [NSJSONSerialization JSONObjectWithData:[line dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL];
        PGIBCheck([event isKindOfClass:NSDictionary.class], @"production source log must contain valid JSON objects");
        [events addObject:event];
    }
    return events;
}
static NSArray<NSDictionary *> *PGIBOfType(NSDictionary *evidence, NSString *type)
{
    NSMutableArray *events = [NSMutableArray array];
    for(NSDictionary *event in evidence[@"events"])
        if([event[@"event_type"] isEqual:type]) [events addObject:event];
    return events;
}
static NSDictionary *PGIBEvent(NSDictionary *evidence, NSString *type)
{
    return PGIBOfType(evidence, type).firstObject ?: @{};
}
static PGExecutionReceipt *PGIBRunUsingLog(NSMutableDictionary *evidence, PGOperate *operate, PGIBApplication *app,
                                         NSArray *nodes, BOOL resolve, PGExecutionPolicy *policy, PGIBEventLog *log)
{
    NSString *directory = log.filePath.stringByDeletingLastPathComponent;
    log.application = app;
    PGCaseSchedule *cases = [[PGCaseSchedule alloc] initWithCases:@[@{@"timeout": @120}]];
    PGExecutionReceipt *receipt = nil;
    NSTimeInterval before = NSProcessInfo.processInfo.systemUptime;
    NSTimeInterval virtualBefore = PGTestUptime;
    @try
    {
        PGOperateResult result = [PGIBClockPlayer traceOperate:operate nodes:nodes inApp:app cases:cases log:log
            timeoutMillis:8000 resolveElement:resolve screen:CGSizeMake(390, 844) policy:policy receipt:&receipt];
        evidence[@"result"] = @(result);
    }
    @finally
    {
        evidence[@"before_uptime"] = @(before);
        evidence[@"after_uptime"] = @(NSProcessInfo.processInfo.systemUptime);
        evidence[@"virtual_before_uptime"] = @(virtualBefore);
        evidence[@"virtual_after_uptime"] = @(PGTestUptime);
        [log finish];
        NSString *source = [NSString stringWithContentsOfFile:log.filePath encoding:NSUTF8StringEncoding error:NULL] ?: @"";
        // Keep the raw source and parsed events even for a failing assertion.
        // The caller can persist the returned evidence without orphaned temp files.
        evidence[@"source_log"] = source;
        evidence[@"timeline"] = [app.timeline copy];
        evidence[@"transport"] = @{@"coordinate_normalized": @(app.normalizedCalls), @"coordinate_offset": @(app.offsetCalls),
            @"gesture_calls": @(app.transportCalls), @"device_gestures": @(PGTestTapCount), @"texts": @(PGTestTextCount),
            @"open_url_calls": @(app.openURLCalls), @"opened_urls": [app.openedURLs copy],
            @"points": [PGTestInjectionPoints copy], @"typed_texts": [PGTestTypedTexts copy],
            @"switches": @(app.switches), @"log_hooks": @(log.hookCalls), @"matching_phases": @(log.matchingPhases),
            @"log_faults": @(log.faultCalls), @"log_fault_delay_ms": @((NSInteger)llround(log.faultDelay * 1000.0)),
            @"state_reads": @(PGTestStateReadCount), @"queries": @(PGTestQueryCount),
            @"element_snapshots": @(PGTestElementSnapshotCount), @"hittable_reads": @(PGTestHittableReadCount),
            @"terminates": @(PGTestTerminateCount), @"launches": @(PGTestLaunchCount)};
        evidence[@"failures"] = @(cases.failCount);
        evidence[@"anomalies"] = [log.anomalies fields];
        evidence[@"receipt"] = receipt ? @{@"execution_id": receipt.executionID ?: @"",
            @"injection_attempted": receipt.injectionAttempted ? @YES : @NO,
            @"final_state": @(receipt.finalState), @"finished_at": @(receipt.finishedAt)} : @{};
        [[NSFileManager defaultManager] removeItemAtPath:directory error:NULL];
        evidence[@"events"] = PGIBEvents(source);
    }
    return receipt;
}
static PGExecutionReceipt *PGIBRun(NSMutableDictionary *evidence, PGOperate *operate, PGIBApplication *app,
                                  NSArray *nodes, BOOL resolve, PGExecutionPolicy *policy,
                                  NSString *phase, NSInteger occurrence)
{
    NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:
        [@"pg-injection-boundary-" stringByAppendingString:NSUUID.UUID.UUIDString]];
    PGIBEventLog *log = [[PGIBEventLog alloc] initWithDirectory:directory];
    log.backgroundPhase = phase; log.backgroundOccurrence = occurrence;
    return PGIBRunUsingLog(evidence, operate, app, nodes, resolve, policy, log);
}
static PGExecutionReceipt *PGIBFaultRun(NSMutableDictionary *evidence, PGOperate *operate,
                                       NSString *eventType, NSString *phase, NSTimeInterval delay)
{
    NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:
        [@"pg-injection-boundary-" stringByAppendingString:NSUUID.UUID.UUIDString]];
    PGIBEventLog *log = [[PGIBEventLog alloc] initWithDirectory:directory];
    log.faultEventType = eventType; log.faultPhase = phase; log.faultDelay = delay;
    return PGIBRunUsingLog(evidence, operate, [PGIBApplication new], @[], NO, PGIBPolicy(), log);
}
static PGExecutionReceipt *PGIBSimpleRun(NSMutableDictionary *evidence, PGOperate *operate, PGIBApplication *app)
{
    return PGIBRun(evidence, operate, app, @[], NO, PGIBPolicy(), nil, 0);
}
static void PGIBVerifyExecution(NSDictionary *evidence, PGExecutionReceipt *receipt, PGOperateResult result,
                               NSInteger gestures, NSInteger texts, NSInteger urls, NSInteger terminates, NSInteger launches,
                               BOOL attempted, XCUIApplicationState state)
{
    NSDictionary *transport = evidence[@"transport"];
    // device_boundary's common PGInject counter includes openURL, while the
    // coordinate wrapper counts gestures separately. Keep both raw facts.
    PGIBCheck([transport[@"gesture_calls"] integerValue] == gestures && [transport[@"device_gestures"] integerValue] == gestures + urls &&
        [transport[@"texts"] integerValue] == texts && [transport[@"open_url_calls"] integerValue] == urls,
        @"actual coordinate/text/URL transport counts must match; no hidden continuation or retry");
    PGIBCheck([evidence[@"result"] integerValue] == result, @"player result must preserve denial, partial execution or transport outcome");
    PGIBCheck([evidence[@"failures"] integerValue] == (result == PGOperateResultExecutionFailed ? 1 : 0),
        @"one execution failure counts once; ownership denials are skipped, not failures");
    PGIBCheck([receipt isKindOfClass:PGExecutionReceipt.class] && receipt.executionID.length > 0 &&
        receipt.injectionAttempted == attempted && receipt.finalState == state,
        @"receipt attempted must reflect actual attempts: preparation is false, any completed/failed first injection is true");
    PGIBCheck(isfinite(receipt.finishedAt) && receipt.finishedAt >= [evidence[@"before_uptime"] doubleValue] &&
        receipt.finishedAt <= [evidence[@"after_uptime"] doubleValue], @"receipt completion must retain real process uptime");
    PGIBCheck(PGIBOfType(evidence, @"action_start").count == 1 && PGIBOfType(evidence, @"action_end").count == 1,
        @"one action must produce one source start/end pair");
    NSDictionary *end = PGIBEvent(evidence, @"action_end");
    id flag = end[@"injection_attempted"];
    PGIBCheck([flag isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)flag) == CFBooleanGetTypeID() &&
        [flag boolValue] == attempted && [end[@"execution_id"] isEqual:receipt.executionID] &&
        [PGIBEvent(evidence, @"action_start")[@"execution_id"] isEqual:receipt.executionID],
        @"source logs and receipt must agree on execution identity and boolean attempt fact");
    PGIBCheck([transport[@"terminates"] integerValue] == terminates && [transport[@"launches"] integerValue] == launches,
        @"actual lifecycle calls must match, including zero calls when synchronous preparation fails");
}
static void PGIBVerifyTransports(NSDictionary *evidence, PGExecutionReceipt *receipt, PGOperateResult result,
                                NSInteger gestures, NSInteger texts, NSInteger urls, BOOL attempted, XCUIApplicationState state)
{
    PGIBVerifyExecution(evidence, receipt, result, gestures, texts, urls, 0, 0, attempted, state);
}
static void PGIBVerify(NSDictionary *evidence, PGExecutionReceipt *receipt, PGOperateResult result,
                      NSInteger gestures, NSInteger texts, BOOL attempted, XCUIApplicationState state)
{
    PGIBVerifyTransports(evidence, receipt, result, gestures, texts, 0, attempted, state);
}
static void PGIBOwnershipDenied(NSDictionary *evidence, PGExecutionReceipt *receipt, NSInteger gestures, BOOL attempted)
{
    PGIBVerify(evidence, receipt, PGOperateResultSkipped, gestures, 0, attempted, XCUIApplicationStateRunningBackground);
    PGIBCheck([evidence[@"transport"][@"switches"] integerValue] == 1, @"the requested construction/log/transport boundary must actually switch ownership");
    BOOL denied = NO;
    for(NSDictionary *event in PGIBOfType(evidence, @"action_blocked"))
        if([event[@"reason"] isEqual:@"target_not_foreground"]) denied = YES;
    PGIBCheck(denied, @"source log must retain the foreground-policy denial");
    for(NSDictionary *entry in evidence[@"timeline"])
        if([entry[@"kind"] isEqual:@"gesture_enter"] || [entry[@"kind"] isEqual:@"text_enter"])
            PGIBCheck([entry[@"state"] integerValue] == XCUIApplicationStateRunningForeground,
                @"no new transport may start after a known background transition");
}
static void PGIBOverBudget(NSDictionary *evidence, NSString *phase, NSString *result)
{
    NSArray *timeouts = PGIBOfType(evidence, @"action_timeout");
    PGIBCheck(timeouts.count == 1, @"one 60-second synchronous injection must yield exactly one over-budget event");
    NSDictionary *timeout = timeouts.firstObject;
    PGIBCheck([timeout[@"latency_class"] isEqual:@"over_budget"] && [timeout[@"result"] isEqual:result] &&
        [timeout[@"action"][@"duration_ms"] integerValue] == 60000 && [timeout[@"timeout_ms"] integerValue] == 8000 &&
        [timeout[@"timing"][@"slowest_phase"] isEqual:phase] &&
        [timeout[@"timing"][@"phases_ms"][phase] integerValue] == 60000,
        @"elapsed injection latency must remain honest, attributed to the entered transport with its actual result");
    PGIBCheck(timeout[@"timeout_class"] == nil && ![timeout[@"cancelled"] boolValue] && ![timeout[@"retryable"] boolValue],
        @"over_budget cannot claim a diagnosed hard timeout, cancellation or safe retry");
    for(NSDictionary *event in evidence[@"events"])
    {
        NSString *type = event[@"event_type"];
        PGIBCheck(![type containsString:@"cancel"] && ![type containsString:@"retry"] && ![type isEqual:@"recovery_episode"],
            @"a synchronous call returning late must not fabricate cancellation, retry or recovery");
    }
}

static NSArray<NSDictionary *> *PGIBRestartPhase(NSDictionary *evidence, NSString *phase)
{
    NSMutableArray *events = [NSMutableArray array];
    for(NSDictionary *event in PGIBOfType(evidence, @"app_restart"))
        if([event[@"phase"] isEqual:phase]) [events addObject:event];
    return events;
}
static void PGIBRestartFact(NSDictionary *evidence, BOOL failed)
{
    NSArray *attempts = PGIBRestartPhase(evidence, @"attempt");
    NSDictionary *counts = evidence[@"anomalies"][@"anomalies"];
    PGIBCheck(attempts.count == 1 && [counts[@"restart_attempts"] integerValue] == 1 &&
        [counts[@"restart_commands_returned"] integerValue] == (failed ? 0 : 1) &&
        [counts[@"restart_execution_failures"] integerValue] == (failed ? 1 : 0),
        @"one entered terminate must produce exactly one actual restart attempt in source events and collector counters");
    NSDictionary *attempt = attempts.firstObject;
    id start = attempt[@"injection_started_uptime"];
    PGIBCheck([start isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)start) != CFBooleanGetTypeID() &&
        isfinite([start doubleValue]) && [start doubleValue] >= [evidence[@"before_uptime"] doubleValue] &&
        [start doubleValue] <= [attempt[@"uptime"] doubleValue],
        @"post-call attempt must retain the real finite pre-terminate uptime");
    NSInteger actualAttemptLogs = 0;
    for(NSDictionary *entry in evidence[@"timeline"])
        if([entry[@"kind"] isEqual:@"restart_log"] && [entry[@"phase"] isEqual:@"attempt"])
        {
            actualAttemptLogs++;
            PGIBCheck([entry[@"terminates"] integerValue] == 1 && [entry[@"launches"] integerValue] == 0,
                @"actual attempt must be logged after terminate returns or throws, and before launch");
        }
    PGIBCheck(actualAttemptLogs == 1 && PGIBRestartPhase(evidence, @"commands_returned").count == (failed ? 0 : 1) &&
        PGIBRestartPhase(evidence, @"execution_failed").count == (failed ? 1 : 0), @"restart source facts must not duplicate or fabricate command return");
    for(NSDictionary *event in PGIBOfType(evidence, @"recovery_episode"))
        PGIBCheck(![event[@"result"] isEqual:@"recovered"], @"lifecycle return or failure alone never proves observed recovery");
}

// Direct event replay into the production ledger/aggregator. No ledger policy
// is reimplemented here. Nonfinite test input is described in JSON evidence,
// while the original NSNumber is still passed unchanged to production.
static void PGIBLedgerSend(NSMutableDictionary *evidence, PGRecoveryLedger *ledger, PGAnomalyTrail *trail,
                          NSDictionary *event, NSTimeInterval now)
{
    [trail noteEvent:event];
    NSArray *derived = [ledger consumeEvent:event uptime:now];
    for(NSDictionary *output in derived) [trail noteEvent:output];
    NSMutableDictionary *recorded = [event mutableCopy];
    id start = recorded[@"injection_started_uptime"];
    if([start isKindOfClass:NSNumber.class] && !isfinite([start doubleValue]))
        recorded[@"injection_started_uptime"] = @{@"input_type": @"NSNumber", @"description": [start description]};
    if(evidence[@"ledger_log"] == nil) evidence[@"ledger_log"] = [NSMutableArray array];
    if(evidence[@"events"] == nil) evidence[@"events"] = [NSMutableArray array];
    [evidence[@"ledger_log"] addObject:@{@"input": recorded, @"uptime": @(now), @"emitted": derived,
        @"active": @(ledger.active), @"awaiting_observation": @(ledger.awaitingObservation)}];
    [evidence[@"events"] addObjectsFromArray:derived];
    evidence[@"anomalies"] = [trail fields];
}
static NSDictionary *PGIBLedgerRestart(NSString *phase, id start)
{
    NSMutableDictionary *event = [@{@"event_type": @"app_restart", @"phase": phase,
        @"restart_id": @"boundary-ledger-restart", @"source": @"injection_boundary_fixture"} mutableCopy];
    if(start != nil) event[@"injection_started_uptime"] = start;
    return event;
}
static NSArray<NSDictionary *> *PGIBLedgerStage(NSDictionary *evidence, NSString *stage)
{
    NSMutableArray *events = [NSMutableArray array];
    for(NSDictionary *event in evidence[@"events"])
        if([event[@"stage"] isEqual:stage]) [events addObject:event];
    return events;
}
static void PGIBLedgerLong(NSMutableDictionary *evidence, BOOL existingRequest)
{
    PGRecoveryLedger *ledger = [PGRecoveryLedger new]; PGAnomalyTrail *trail = [PGAnomalyTrail new];
    if(existingRequest)
        PGIBLedgerSend(evidence, ledger, trail, @{@"event_type": @"hang_detected", @"reason": @"boundary_request"}, 90);
    PGIBLedgerSend(evidence, ledger, trail, PGIBLedgerRestart(@"preparing", nil), 100);
    PGIBCheck(PGIBLedgerStage(evidence, @"started").count == (existingRequest ? 1 : 0) &&
        PGIBLedgerStage(evidence, @"attempt").count == 0, @"preparing is intent only and cannot create or count an actual attempt");
    PGIBLedgerSend(evidence, ledger, trail, PGIBLedgerRestart(@"attempt", @100), 160);
    NSArray *starts = PGIBLedgerStage(evidence, @"started"), *finishes = PGIBLedgerStage(evidence, @"finished");
    NSDictionary *finish = finishes.firstObject;
    NSInteger duration = existingRequest ? 70000 : 60000;
    PGIBCheck(starts.count == 1 && PGIBLedgerStage(evidence, @"attempt").count == 1 && finishes.count == 1 &&
        [finish[@"episode_id"] isEqual:starts.firstObject[@"episode_id"]] && [finish[@"attempts"] integerValue] == 1 &&
        [finish[@"duration_ms"] integerValue] == duration && [finish[@"result"] isEqual:@"unknown"] &&
        [finish[@"reason"] isEqual:@"observation_time_budget"] && !ledger.active && !ledger.awaitingObservation,
        @"delayed actual attempt must bind before budget expiry: one episode, one attempt, full blocking duration, unknown immediately");
    // Replayed attempt and late command return must not resurrect an expired
    // episode, double-count its duration or manufacture observed recovery.
    PGIBLedgerSend(evidence, ledger, trail, PGIBLedgerRestart(@"attempt", @100), 160);
    PGIBLedgerSend(evidence, ledger, trail, PGIBLedgerRestart(@"commands_returned", @100), 160);
    PGIBLedgerSend(evidence, ledger, trail, @{@"event_type": @"task_end"}, 161);
    NSDictionary *counts = evidence[@"anomalies"][@"anomalies"];
    PGIBCheck(PGIBLedgerStage(evidence, @"started").count == 1 && PGIBLedgerStage(evidence, @"finished").count == 1 &&
        !ledger.active && !ledger.awaitingObservation && [counts[@"restart_attempts"] integerValue] == 1 &&
        [counts[@"recovery_duration_ms"] integerValue] == duration && [counts[@"recovery_episodes_unknown"] integerValue] == 1 &&
        [counts[@"recovery_episodes_recovered"] integerValue] == 0,
        @"late returns/replay cannot rebuild an expired episode or inflate its collector totals");
}
static void PGIBLedgerFallback(NSMutableDictionary *evidence, id start)
{
    PGRecoveryLedger *ledger = [PGRecoveryLedger new]; PGAnomalyTrail *trail = [PGAnomalyTrail new];
    PGIBLedgerSend(evidence, ledger, trail, PGIBLedgerRestart(@"attempt", start), 160);
    PGIBLedgerSend(evidence, ledger, trail, PGIBLedgerRestart(@"commands_returned", start), 160);
    PGIBCheck(ledger.active && ledger.awaitingObservation && PGIBLedgerStage(evidence, @"finished").count == 0,
        @"legacy or invalid start must use receipt time, without a fabricated prior budget expiry");
    PGIBLedgerSend(evidence, ledger, trail, @{@"event_type": @"task_end"}, 161);
    NSArray *finishes = PGIBLedgerStage(evidence, @"finished"); NSDictionary *finish = finishes.firstObject;
    NSDictionary *counts = evidence[@"anomalies"][@"anomalies"];
    PGIBCheck(PGIBLedgerStage(evidence, @"started").count == 1 && finishes.count == 1 &&
        [finish[@"duration_ms"] integerValue] == 1000 && [finish[@"attempts"] integerValue] == 1 &&
        [finish[@"result"] isEqual:@"unknown"] && [finish[@"reason"] isEqual:@"run_ended"] &&
        [counts[@"restart_attempts"] integerValue] == 1 && [counts[@"recovery_duration_ms"] integerValue] == 1000 &&
        [counts[@"recovery_episodes_recovered"] integerValue] == 0 && !ledger.active,
        @"fallback must retain the old event-time origin and unknown result in both ledger and collector");
}

NSArray<NSDictionary *> *PGInjectionBoundaryScenarios(void)
{
    NSMutableArray *results = [NSMutableArray array];
    void (^scenario)(NSString *, void (^)(NSMutableDictionary *)) = ^(NSString *name, void (^body)(NSMutableDictionary *)) {
        PGResetTestTransport();
        NSMutableDictionary *evidence = [NSMutableDictionary dictionary];
        BOOL passed = YES; NSString *reason = @"";
        @try { body(evidence); }
        @catch(NSException *exception) { passed = NO; reason = exception.reason ?: exception.name; }
        @finally { PGResetTestTransport(); }
        [results addObject:@{@"name": name, @"passed": @(passed), @"reason": reason, @"evidence": evidence}];
    };

    scenario(@"injection_bare_click_background_during_normalized_coordinate", ^(NSMutableDictionary *e) {
        PGIBApplication *app = [PGIBApplication new]; app.backgroundNormalizedCall = 1;
        PGExecutionReceipt *r = PGIBSimpleRun(e, PGIBOperate(@"CLICK"), app);
        PGIBOwnershipDenied(e, r, 0, NO);
    });
    scenario(@"injection_double_tap_background_during_point_coordinate", ^(NSMutableDictionary *e) {
        PGIBApplication *app = [PGIBApplication new]; app.backgroundOffsetCall = 1;
        PGExecutionReceipt *r = PGIBSimpleRun(e, PGIBOperate(@"DOUBLE_TAP"), app);
        PGIBOwnershipDenied(e, r, 0, NO);
    });
    scenario(@"injection_swipe_background_during_destination_coordinate", ^(NSMutableDictionary *e) {
        PGIBApplication *app = [PGIBApplication new]; app.backgroundOffsetCall = 2;
        PGExecutionReceipt *r = PGIBSimpleRun(e, PGIBOperate(@"SWIPE_UP"), app);
        PGIBOwnershipDenied(e, r, 0, NO);
    });
    scenario(@"injection_drag_background_during_destination_coordinate", ^(NSMutableDictionary *e) {
        PGIBApplication *app = [PGIBApplication new]; app.backgroundOffsetCall = 2;
        PGOperate *operate = PGIBPath(); operate.act = @"DRAG";
        PGExecutionReceipt *r = PGIBSimpleRun(e, operate, app);
        PGIBOwnershipDenied(e, r, 0, NO);
    });
    scenario(@"injection_normalized_preparation_exception_is_zero_attempt", ^(NSMutableDictionary *e) {
        PGIBApplication *app = [PGIBApplication new]; app.throwNormalizedCall = 1;
        PGExecutionReceipt *r = PGIBSimpleRun(e, PGIBOperate(@"CLICK"), app);
        PGIBVerify(e, r, PGOperateResultExecutionFailed, 0, 0, NO, XCUIApplicationStateRunningForeground);
        PGIBCheck(app.normalizedCalls == 1, @"normalized setup exception must be exercised without retry");
    });
    scenario(@"injection_point_preparation_exception_is_zero_attempt", ^(NSMutableDictionary *e) {
        PGIBApplication *app = [PGIBApplication new]; app.throwOffsetCall = 1;
        PGExecutionReceipt *r = PGIBSimpleRun(e, PGIBOperate(@"CLICK"), app);
        PGIBVerify(e, r, PGOperateResultExecutionFailed, 0, 0, NO, XCUIApplicationStateRunningForeground);
        PGIBCheck(app.offsetCalls == 1, @"point setup failure after origin construction is still preparation, not attempted injection");
    });
    scenario(@"injection_click_phase_log_loses_foreground", ^(NSMutableDictionary *e) {
        PGIBApplication *app = [PGIBApplication new];
        PGExecutionReceipt *r = PGIBRun(e, PGIBOperate(@"CLICK"), app, @[], NO, PGIBPolicy(), @"inject_gesture", 1);
        PGIBOwnershipDenied(e, r, 0, NO);
    });
    scenario(@"injection_bound_click_phase_log_loses_foreground", ^(NSMutableDictionary *e) {
        PGIBApplication *app = [PGIBApplication new]; PGOperate *operate = PGIBOperate(@"CLICK");
        NSArray *nodes = PGIBBoundTarget(operate);
        PGExecutionReceipt *r = PGIBRun(e, operate, app, nodes, YES, PGIBPolicy(), @"inject_gesture", 1);
        PGIBCheck(PGTestQueryCount == 1 && PGTestElementSnapshotCount == 2 && PGTestHittableReadCount == 0 &&
            [PGIBEvent(e, @"target_binding")[@"result"] isEqual:@"verified"], @"real binding must verify the live target before its coordinate transport");
        PGIBOwnershipDenied(e, r, 0, NO);
    });
    scenario(@"injection_type_focus_phase_log_blocks_both_transports", ^(NSMutableDictionary *e) {
        PGIBApplication *app = [PGIBApplication new];
        PGExecutionReceipt *r = PGIBRun(e, PGIBOperate(@"TYPE"), app, @[], NO, PGIBPolicy(), @"inject_gesture", 1);
        PGIBOwnershipDenied(e, r, 0, NO);
    });
    scenario(@"injection_focused_type_text_phase_log_is_zero_attempt", ^(NSMutableDictionary *e) {
        PGIBApplication *app = [PGIBApplication new]; PGOperate *operate = PGIBOperate(@"TYPE");
        operate.rect = (PGElementRect){0, 0, 0, 0};
        PGExecutionReceipt *r = PGIBRun(e, operate, app, @[], NO, PGIBPolicy(), @"inject_text", 1);
        PGIBOwnershipDenied(e, r, 0, NO);
    });
    scenario(@"injection_type_background_after_focus_is_partial_attempt", ^(NSMutableDictionary *e) {
        PGIBApplication *app = [PGIBApplication new]; app.backgroundAfterTransport = 1;
        PGExecutionReceipt *r = PGIBSimpleRun(e, PGIBOperate(@"TYPE"), app);
        PGIBOwnershipDenied(e, r, 1, YES);
    });
    scenario(@"injection_type_second_phase_log_preserves_focus_attempt", ^(NSMutableDictionary *e) {
        PGIBApplication *app = [PGIBApplication new];
        PGExecutionReceipt *r = PGIBRun(e, PGIBOperate(@"TYPE"), app, @[], NO, PGIBPolicy(), @"inject_text", 1);
        PGIBOwnershipDenied(e, r, 1, YES);
    });
    scenario(@"injection_path_background_after_first_segment_stops_remainder", ^(NSMutableDictionary *e) {
        PGIBApplication *app = [PGIBApplication new]; app.backgroundAfterTransport = 1;
        PGExecutionReceipt *r = PGIBSimpleRun(e, PGIBPath(), app);
        PGIBOwnershipDenied(e, r, 1, YES);
    });
    scenario(@"injection_path_background_after_second_segment_stops_third", ^(NSMutableDictionary *e) {
        PGIBApplication *app = [PGIBApplication new]; app.backgroundAfterTransport = 2;
        PGExecutionReceipt *r = PGIBSimpleRun(e, PGIBPath(), app);
        PGIBOwnershipDenied(e, r, 2, YES);
    });
    scenario(@"injection_path_second_segment_log_requires_fresh_state_check", ^(NSMutableDictionary *e) {
        PGIBApplication *app = [PGIBApplication new];
        PGExecutionReceipt *r = PGIBRun(e, PGIBPath(), app, @[], NO, PGIBPolicy(), @"inject_gesture", 2);
        PGIBCheck([e[@"transport"][@"log_hooks"] integerValue] == 1, @"PATH must expose a phase boundary for the second segment");
        PGIBOwnershipDenied(e, r, 1, YES);
    });
    scenario(@"injection_foreground_click_exactly_once", ^(NSMutableDictionary *e) {
        PGExecutionReceipt *r = PGIBSimpleRun(e, PGIBOperate(@"CLICK"), [PGIBApplication new]);
        PGIBVerify(e, r, PGOperateResultSuccess, 1, 0, YES, XCUIApplicationStateRunningForeground);
        PGIBCheck([PGIBEvent(e, @"action_end")[@"result"] isEqual:@"success"], @"ordinary foreground click must retain success");
    });
    scenario(@"injection_foreground_path_preserves_all_three_segments", ^(NSMutableDictionary *e) {
        PGExecutionReceipt *r = PGIBSimpleRun(e, PGIBPath(), [PGIBApplication new]);
        PGIBVerify(e, r, PGOperateResultSuccess, 3, 0, YES, XCUIApplicationStateRunningForeground);
        PGIBCheck([e[@"transport"][@"points"] isEqual:@[@[@40, @200], @[@90, @260], @[@140, @320]]],
            @"real PGCommandPlayer path conversion must preserve ordered segment origins");
    });
    scenario(@"injection_foreground_type_focus_then_text_once", ^(NSMutableDictionary *e) {
        PGExecutionReceipt *r = PGIBSimpleRun(e, PGIBOperate(@"TYPE"), [PGIBApplication new]);
        PGIBVerify(e, r, PGOperateResultSuccess, 1, 1, YES, XCUIApplicationStateRunningForeground);
        PGIBCheck([e[@"transport"][@"typed_texts"] isEqual:@[@"boundary fixture"]], @"TYPE must retain its actual text payload");
    });
    scenario(@"injection_dedicated_policy_allows_cancel_once", ^(NSMutableDictionary *e) {
        PGOperate *cancel = PGIBOperate(@"CLICK"); PGExecutionPolicy *policy = PGIBCancelPolicy(cancel);
        PGExecutionReceipt *r = PGIBRun(e, cancel, [PGIBApplication new], @[], NO, policy, nil, 0);
        PGIBVerify(e, r, PGOperateResultSuccess, 1, 0, YES, XCUIApplicationStateRunningForeground);
        PGIBCheck(policy.protectedScene && [[policy denialForOperate:cancel nodes:@[] foreground:YES resolveElement:NO] isEqual:@"protected_scene"],
            @"dedicated Cancel permit remains one-use and its execution does not release scene protection");
    });
    scenario(@"injection_protected_scene_rejects_ordinary_action", ^(NSMutableDictionary *e) {
        PGExecutionPolicy *policy = PGIBPolicy(); [policy holdForScene:@"paywall"];
        PGExecutionReceipt *r = PGIBRun(e, PGIBOperate(@"CLICK"), [PGIBApplication new], @[], NO, policy, nil, 0);
        PGIBVerify(e, r, PGOperateResultSkipped, 0, 0, NO, XCUIApplicationStateRunningForeground);
        PGIBCheck(policy.protectedScene && [PGIBEvent(e, @"action_blocked")[@"reason"] isEqual:@"protected_scene"],
            @"final foreground checks must never grant ordinary actions a protected-scene permit");
    });
    scenario(@"injection_cancel_permit_cannot_override_background_log_hook", ^(NSMutableDictionary *e) {
        PGOperate *cancel = PGIBOperate(@"CLICK"); PGExecutionPolicy *policy = PGIBCancelPolicy(cancel);
        PGExecutionReceipt *r = PGIBRun(e, cancel, [PGIBApplication new], @[], NO, policy, @"inject_gesture", 1);
        PGIBOwnershipDenied(e, r, 0, NO);
        PGIBCheck(policy.protectedScene, @"blocked Cancel must retain scene protection");
    });
    scenario(@"injection_entered_60s_transport_remains_success_and_over_budget", ^(NSMutableDictionary *e) {
        PGTestInjectionMillis = 60000;
        PGExecutionReceipt *r = PGIBSimpleRun(e, PGIBOperate(@"CLICK"), [PGIBApplication new]);
        PGIBVerify(e, r, PGOperateResultSuccess, 1, 0, YES, XCUIApplicationStateRunningForeground);
        PGIBOverBudget(e, @"inject_gesture", @"success");
    });
    scenario(@"injection_entered_60s_transport_exception_is_not_retried", ^(NSMutableDictionary *e) {
        PGTestInjectionMillis = 60000; PGTestInjectionFailures = 1;
        PGExecutionReceipt *r = PGIBSimpleRun(e, PGIBOperate(@"CLICK"), [PGIBApplication new]);
        PGIBVerify(e, r, PGOperateResultExecutionFailed, 1, 0, YES, XCUIApplicationStateRunningForeground);
        PGIBOverBudget(e, @"inject_gesture", @"execution_failed");
        PGIBCheck([PGIBEvent(e, @"action_end")[@"timing"][@"failure_phase"] isEqual:@"inject_gesture"],
            @"late injection failure retains its source phase and conservative attempt fact");
    });
    scenario(@"injection_entered_60s_text_remains_success_and_over_budget", ^(NSMutableDictionary *e) {
        PGTestTextMillis = 60000;
        PGExecutionReceipt *r = PGIBSimpleRun(e, PGIBOperate(@"TYPE"), [PGIBApplication new]);
        PGIBVerify(e, r, PGOperateResultSuccess, 1, 1, YES, XCUIApplicationStateRunningForeground);
        PGIBOverBudget(e, @"inject_text", @"success");
        PGIBCheck([PGIBEvent(e, @"action_end")[@"timing"][@"phases_ms"][@"inject_gesture"] integerValue] == 0,
            @"long text entry cannot be charged to its completed focus tap");
    });
    scenario(@"injection_relative_schema_preparation_failure_is_zero_url_attempt", ^(NSMutableDictionary *e) {
        PGOperate *operate = PGIBOperate(@"SCHEMA"); operate.name = @"relative/path";
        PGExecutionReceipt *r = PGIBSimpleRun(e, operate, [PGIBApplication new]);
        PGIBVerify(e, r, PGOperateResultExecutionFailed, 0, 0, NO, XCUIApplicationStateRunningForeground);
        PGIBCheck([e[@"transport"][@"opened_urls"] count] == 0 &&
            [PGIBEvent(e, @"action_end")[@"result"] isEqual:@"execution_failed"],
            @"a relative URL must fail preparation without entering openURL or claiming an injection attempt");
    });
    scenario(@"injection_valid_schema_enters_open_url_once", ^(NSMutableDictionary *e) {
        PGOperate *operate = PGIBOperate(@"SCHEMA"); operate.name = @"boundary-fixture://open/item";
        PGExecutionReceipt *r = PGIBSimpleRun(e, operate, [PGIBApplication new]);
        PGIBVerifyTransports(e, r, PGOperateResultSuccess, 0, 0, 1, YES, XCUIApplicationStateRunningForeground);
        PGIBCheck([e[@"transport"][@"opened_urls"] isEqual:@[@"boundary-fixture://open/item"]] &&
            [PGIBEvent(e, @"action_end")[@"result"] isEqual:@"success"],
            @"valid scheme must retain the real openURL API call and its unchanged payload");
    });
    scenario(@"injection_restart_first_log_exception_precedes_all_lifecycle_apis", ^(NSMutableDictionary *e) {
        PGOperate *operate = PGIBOperate(@"RESTART"); operate.restartSource = @"injection_boundary_fixture";
        PGExecutionReceipt *r = PGIBFaultRun(e, operate, @"app_restart", nil, 0);
        NSString *firstPhase = PGIBEvent(e, @"app_restart")[@"phase"];
        PGIBCheck([@[@"preparing", @"attempt"] containsObject:firstPhase] &&
            [e[@"transport"][@"log_faults"] integerValue] == 1 &&
            [e[@"transport"][@"terminates"] integerValue] == 0 && [e[@"transport"][@"launches"] integerValue] == 0,
            @"fault must hit the first restart diagnostic, including old attempt spelling, before any lifecycle API");
        PGIBCheck([e[@"anomalies"][@"anomalies"][@"restart_attempts"] integerValue] == 0 &&
            [e[@"anomalies"][@"anomalies"][@"restart_commands_returned"] integerValue] == 0,
            @"pre-injection logging failure must leave actual restart counters at zero, not merely receipt attempted=false");
        PGIBVerify(e, r, PGOperateResultExecutionFailed, 0, 0, NO, XCUIApplicationStateRunningForeground);
        PGIBCheck([e[@"transport"][@"log_faults"] integerValue] == 1 &&
            [PGIBEvent(e, @"action_end")[@"result"] isEqual:@"execution_failed"] &&
            [PGIBEvent(e, @"action_end")[@"timing"][@"failure_phase"] length] > 0,
            @"first restart diagnostic hook must preserve the execution failure without entering a lifecycle API");
    });
    scenario(@"injection_60s_throwing_phase_log_is_diagnostic_not_injection_budget", ^(NSMutableDictionary *e) {
        PGExecutionReceipt *r = PGIBFaultRun(e, PGIBOperate(@"CLICK"), @"action_phase", @"inject_gesture", 60.0);
        PGIBVerify(e, r, PGOperateResultExecutionFailed, 0, 0, NO, XCUIApplicationStateRunningForeground);
        NSDictionary *end = PGIBEvent(e, @"action_end"), *timing = end[@"timing"];
        NSNumber *injectMillis = timing[@"phases_ms"][@"inject_gesture"];
        BOOL persistedPhase = NO;
        for(NSDictionary *event in PGIBOfType(e, @"action_phase"))
            if([event[@"phase"] isEqual:@"inject_gesture"]) persistedPhase = YES;
        PGIBCheck([e[@"transport"][@"log_faults"] integerValue] == 1 && persistedPhase &&
            [e[@"virtual_after_uptime"] doubleValue] - [e[@"virtual_before_uptime"] doubleValue] == 60.0,
            @"the persisted injection-phase hook must really advance virtual time by 60 seconds and throw once");
        PGIBCheck([timing[@"diagnostic_overhead_ms"] integerValue] == 60000 &&
            [injectMillis isKindOfClass:NSNumber.class] && injectMillis.integerValue == 0 &&
            [end[@"action"][@"duration_ms"] integerValue] == 0,
            @"throwing synchronous diagnostics must retain all 60000ms overhead, zero injection time and zero action-budget time");
        PGIBCheck([end[@"result"] isEqual:@"execution_failed"] && [timing[@"failure_phase"] isEqual:@"inject_gesture"] &&
            PGIBOfType(e, @"action_timeout").count == 0 && [e[@"anomalies"][@"anomalies"][@"action_timeout"] integerValue] == 0,
            @"logging failure remains a counted execution failure without a false over-budget source event or anomaly");
    });
    scenario(@"injection_restart_success_counts_one_actual_attempt", ^(NSMutableDictionary *e) {
        PGOperate *operate = PGIBOperate(@"RESTART"); operate.restartSource = @"injection_boundary_fixture";
        PGExecutionReceipt *r = PGIBSimpleRun(e, operate, [PGIBApplication new]);
        PGIBVerifyExecution(e, r, PGOperateResultSuccess, 0, 0, 0, 1, 1, YES, XCUIApplicationStateRunningForeground);
        PGIBRestartFact(e, NO);
    });
    scenario(@"injection_restart_terminate_exception_counts_one_actual_attempt", ^(NSMutableDictionary *e) {
        PGTestLifecycleFailure = @"terminate";
        PGOperate *operate = PGIBOperate(@"RESTART"); operate.restartSource = @"injection_boundary_fixture";
        PGExecutionReceipt *r = PGIBSimpleRun(e, operate, [PGIBApplication new]);
        PGIBVerifyExecution(e, r, PGOperateResultExecutionFailed, 0, 0, 0, 1, 0, YES, XCUIApplicationStateRunningForeground);
        PGIBRestartFact(e, YES);
    });
    scenario(@"injection_ledger_delayed_attempt_preserves_60s_without_request", ^(NSMutableDictionary *e) {
        PGIBLedgerLong(e, NO);
    });
    scenario(@"injection_ledger_delayed_attempt_binds_active_request_without_overlap", ^(NSMutableDictionary *e) {
        PGIBLedgerLong(e, YES);
    });
    scenario(@"injection_ledger_legacy_missing_start_retains_event_time", ^(NSMutableDictionary *e) {
        PGIBLedgerFallback(e, nil);
    });
    scenario(@"injection_ledger_invalid_start_values_fall_back_to_event_time", ^(NSMutableDictionary *e) {
        NSArray *inputs = @[
            @{@"name": @"string", @"value": @"100"}, @{@"name": @"null", @"value": NSNull.null},
            @{@"name": @"boolean_true", @"value": @YES}, @{@"name": @"boolean_false", @"value": @NO},
            @{@"name": @"zero", @"value": @0}, @{@"name": @"negative", @"value": @-1},
            @{@"name": @"future", @"value": @161}, @{@"name": @"nan", @"value": @(NAN)},
            @{@"name": @"positive_infinity", @"value": @(INFINITY)}, @{@"name": @"negative_infinity", @"value": @(-INFINITY)}];
        NSMutableArray *cases = [NSMutableArray array]; e[@"cases"] = cases;
        for(NSDictionary *input in inputs)
        {
            NSMutableDictionary *item = [@{@"input_name": input[@"name"]} mutableCopy];
            [cases addObject:item];
            PGIBLedgerFallback(item, input[@"value"]);
        }
    });
    return results;
}
