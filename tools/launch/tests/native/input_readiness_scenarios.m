#import "input_readiness_scenarios.h"
#import "PGOperatePlayer.h"
#import "PGActionTiming.h"
#import "PGModel.h"
#import "PGImageGate.h"
#import "PGStepScreen.h"
#include <math.h>
#if __has_include("PGInputReadiness.h")
#import "PGInputReadiness.h"
#endif

// Only device keyboard/query/wait/snapshot data and clocks are simulated.
// The actual Player, InjectionGuard, policy, timing, log and receipt run here.
@interface PGIRClockPlayer : PGOperatePlayer
@end
@implementation PGIRClockPlayer
+ (PGActionTiming *)actionTiming
{
    return [[PGActionTiming alloc] initWithClock:^NSTimeInterval { return PGTestUptime; }];
}
#if __has_include("PGInputReadiness.h")
+ (PGInputReadiness *)inputReadiness
{
    return [[PGInputReadiness alloc] initWithClock:^NSTimeInterval { return PGTestUptime; }];
}
#endif
@end

@interface PGIRKeyboard : XCUIElement
@property (nonatomic) BOOL initiallyReady;
@property (nonatomic) NSInteger readyOnWait, waits, queries;
@property (nonatomic) BOOL throwWait, throwQuery;
@property (nonatomic) NSTimeInterval waitAdvance;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *timeouts;
@property (nonatomic, copy) void (^onWait)(NSInteger);
@property (nonatomic, copy) void (^onInitialQuery)(void);
- (BOOL)waitForExistenceWithTimeout:(NSTimeInterval)timeout;
@end
@implementation PGIRKeyboard
- (instancetype)init
{
    if((self = [super init])) { _waitAdvance = -1; _timeouts = [NSMutableArray array]; }
    return self;
}
- (BOOL)exists
{
    self.queries++;
    if(self.throwQuery) @throw [NSException exceptionWithName:@"PGIRQueryTransport" reason:@"initial keyboard existence query failed" userInfo:nil];
    if(self.queries == 1 && self.onInitialQuery) self.onInitialQuery();
    return self.initiallyReady || (self.readyOnWait > 0 && self.waits >= self.readyOnWait);
}
- (BOOL)waitForExistenceWithTimeout:(NSTimeInterval)timeout
{
    self.waits++;
    [self.timeouts addObject:@(timeout)];
    PGTestUptime += self.waitAdvance >= 0 ? self.waitAdvance : timeout;
    if(self.throwWait) @throw [NSException exceptionWithName:@"PGIRWaitTransport" reason:@"keyboard wait transport failed" userInfo:nil];
    if(self.onWait) self.onWait(self.waits);
    return self.exists;
}
@end

@interface PGIRApplication : XCUIApplication
@property (nonatomic, strong) PGIRKeyboard *fixtureKeyboard;
@property (nonatomic) BOOL throwText;
@property (nonatomic) NSTimeInterval diagnosticTextDelay;
@property (nonatomic) NSInteger diagnosticTextCallbacks;
@end
@implementation PGIRApplication
- (instancetype)init
{
    if((self = [super init]))
    {
        self.state = XCUIApplicationStateRunningForeground;
        self.frame = CGRectMake(0, 0, 390, 844);
        _fixtureKeyboard = [PGIRKeyboard new];
        self.keyboards = [XCUIElementQuery new];
        self.keyboards.allElementsBoundByIndex = @[_fixtureKeyboard];
    }
    return self;
}
- (void)typeText:(NSString *)text
{
    [super typeText:text];
    if(self.throwText) @throw [NSException exceptionWithName:@"PGIRTextTransport" reason:@"text transport failed" userInfo:nil];
}
@end

// Preserve real serialization. The callback advances only the diagnostic clock;
// it does not grant/revoke policy or return a fabricated Player result.
@interface PGIRDelayedLog : PGEventLog
@property (nonatomic, weak) PGIRApplication *fixture;
@end
@implementation PGIRDelayedLog
- (void)recordEventType:(NSString *)type fields:(NSDictionary *)fields
{
    [super recordEventType:type fields:fields];
    if([type isEqual:@"action_phase"] && [fields[@"phase"] isEqual:@"inject_text"])
    {
        self.fixture.diagnosticTextCallbacks++;
        PGTestUptime += self.fixture.diagnosticTextDelay;
    }
}
@end

static NSMutableDictionary *PGIREvidence;
static void IRCheck(BOOL condition, NSString *message)
{
    if(!condition) @throw [NSException exceptionWithName:@"InputReadinessScenario" reason:message userInfo:nil];
}
static PGElementNode *IRNode(NSString *type, NSString *identifier, NSString *label, BOOL interactive)
{
    PGElementNode *node = [PGElementNode new];
    node.type = type; node.identifier = identifier; node.label = label; node.value = @"";
    node.rect = (PGElementRect){29, 602, 330, 122};
    node.enabled = @YES; node.visible = YES; node.interactive = interactive;
    node.clickable = interactive; node.children = @[];
    return node;
}
static NSArray *IRSource(void)
{
    // The blank-id/blank-label TextView is intentional: a semantic input source
    // may be unlabelled, just as the original keyboard_query failure was.
    PGElementNode *input = IRNode(@"TextView", @"", @"", YES);
    PGElementNode *text = IRNode(@"StaticText", @"heading", @"Notes", NO);
    text.rect = (PGElementRect){20, 120, 220, 40};
    return @[input, text];
}
static PGOperate *IRType(NSArray *nodes, BOOL useModel)
{
    PGOperate *operate;
    if(useModel)
    {
        PGModel *model = [[PGModel alloc] initWithAgent:PGAgentKindNStepQ];
        model.skipRestart = YES;
        operate = [model operateForNodes:nodes activity:@"Generic.Input"];
        IRCheck([operate.act isEqual:@"TYPE"] && [operate.name isEqual:@"TextView"], @"real model must select the sole semantic TextView as TYPE");
    }
    else
    {
        operate = [PGOperate new]; operate.act = @"TYPE"; operate.name = @"TextView";
        operate.rect = (PGElementRect){29, 602, 330, 122};
    }
    operate.text = @"bounded input";
    return operate;
}
static NSDictionary *IREvent(NSDictionary *run, NSString *kind)
{
    for(NSDictionary *event in run[@"events"]) if([event[@"event_type"] isEqual:kind]) return event;
    return @{};
}
static NSDictionary *IRRunOperate(PGIRApplication *app, NSArray *nodes, PGOperate *operate, BOOL resolveElement, NSInteger expectedFocus)
{
    PGExecutionPolicy *policy = [[PGExecutionPolicy alloc] initWithAllowsRestart:NO];
    PGCaseSchedule *cases = [[PGCaseSchedule alloc] initWithCases:@[@{@"timeout": @120}]];
    NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    PGIRDelayedLog *log = [[PGIRDelayedLog alloc] initWithDirectory:directory]; log.fixture = app;
    PGExecutionReceipt *receipt = nil;
    PGOperateResult result = [PGIRClockPlayer traceOperate:operate nodes:nodes inApp:app cases:cases log:log
        timeoutMillis:8000 resolveElement:resolveElement screen:CGSizeMake(390, 844) policy:policy receipt:&receipt];
    [log finish];
    NSMutableArray *events = [NSMutableArray array];
    NSString *raw = [NSString stringWithContentsOfFile:log.filePath encoding:NSUTF8StringEncoding error:NULL];
    for(NSString *line in [raw componentsSeparatedByString:@"\n"])
    {
        if(line.length == 0) continue;
        id event = [NSJSONSerialization JSONObjectWithData:[line dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL];
        IRCheck([event isKindOfClass:NSDictionary.class], @"real EventLog must serialize valid JSON");
        [events addObject:event];
    }
    [[NSFileManager defaultManager] removeItemAtPath:directory error:NULL];
    NSDictionary *run = @{@"result": @(result), @"events": events, @"failures": @(cases.failCount)};
    [PGIREvidence addEntriesFromDictionary:run];
    PGIREvidence[@"transport"] = @{@"focus_calls": @(PGTestTapCount), @"text_calls": @(PGTestTextCount),
        @"waits": @(app.fixtureKeyboard.waits), @"wait_timeouts": app.fixtureKeyboard.timeouts,
        @"keyboard_queries": @(app.fixtureKeyboard.queries), @"virtual_elapsed_ms": @((PGTestUptime - 100) * 1000),
        @"diagnostic_text_callbacks": @(app.diagnosticTextCallbacks), @"binding_queries": @(PGTestQueryCount),
        @"expected_focus_calls": @(expectedFocus), @"resolve_element": @(resolveElement)};
    PGIREvidence[@"policy_protected_at_end"] = @(policy.protectedScene);
    if(receipt) PGIREvidence[@"receipt"] = @{@"execution_id": receipt.executionID,
        @"injection_attempted": @(receipt.injectionAttempted), @"final_state": @(receipt.finalState)};
    IRCheck(PGTestTapCount == expectedFocus, @"focus count must match the explicit expectation; never guess a point or refocus");
    IRCheck(receipt != nil && receipt.injectionAttempted == (expectedFocus > 0), @"real receipt must distinguish rejected-before-injection from a focus attempt");
    IRCheck([IREvent(run, @"action_start")[@"execution_id"] isEqual:receipt.executionID] &&
        [IREvent(run, @"action_end")[@"execution_id"] isEqual:receipt.executionID], @"receipt and serialized boundaries must refer to the same execution");
    IRCheck(app.fixtureKeyboard.waits <= 4, @"at most four keyboard waits");
    for(NSNumber *timeout in app.fixtureKeyboard.timeouts)
        IRCheck(fabs(timeout.doubleValue - 0.2) < 0.0001, @"each existence wait must be bounded at0.2s");
    return run;
}
static NSDictionary *IRRun(PGIRApplication *app, NSArray *nodes, BOOL useModel, NSInteger expectedFocus)
{
    return IRRunOperate(app, nodes, IRType(nodes, useModel), NO, expectedFocus);
}
// These are recorded source geometries, not guessed alternative touch points.
// E2382 source attributes: TextView clickableNO/interactiveYES, StaticText
// clickableYES/interactiveYES. Labels below are deliberately generic.
static NSArray *IRFocusSource(NSString *variant, BOOL named)
{
    PGElementNode *input = IRNode(@"TextView", named ? @"entry" : @"", @"", YES);
    input.clickable = NO; input.rect = (PGElementRect){29, 702, 344, 122};
    PGElementNode *other = IRNode(@"StaticText", @"send", @"Send", YES);
    other.rect = (PGElementRect){25, 763, 351, 51};
    if([variant isEqual:@"moved"]) other.rect = (PGElementRect){25, 640, 351, 51};
    else if([variant isEqual:@"parent"])
    {
        other.type = @"Other"; other.identifier = @"container"; other.label = @"";
        other.rect = (PGElementRect){0, 0, 390, 844}; other.children = @[input];
        return @[other];
    }
    else if([variant isEqual:@"sibling_cell"] || [variant isEqual:@"fake_path_container"])
    {
        other.type = [variant isEqual:@"sibling_cell"] ? @"Cell" : @"View";
        other.identifier = @"large-sibling"; other.label = @"";
        other.rect = (PGElementRect){0, 0, 390, 844};
        // Deliberately flat: a plausible path prefix does not create ancestry.
        if([variant isEqual:@"fake_path_container"])
        { other.path = @"View[0]"; input.path = @"View[0]/TextView[0]"; }
    }
    else if([variant isEqual:@"large_button"])
    { other.type = @"Button"; other.rect = (PGElementRect){0, 0, 390, 844}; }
    else if([variant isEqual:@"floating_button"])
    { other.type = @"Button"; other.identifier = @"floating"; other.label = @"Menu"; other.rect = (PGElementRect){190, 750, 30, 50}; }
    else if([variant isEqual:@"disabled"]) other.enabled = @NO;
    else if([variant isEqual:@"invisible"]) other.visible = NO;
    else if([variant isEqual:@"clickable_only"]) other.interactive = NO;
    else if([variant isEqual:@"interactive_only"])
    { other.type = @"Other"; other.clickable = NO; }
    return @[input, other];
}
static NSDictionary *IRFocusRun(PGIRApplication *app, NSArray *nodes, BOOL resolveElement, NSInteger expectedFocus)
{
    PGElementNode *input = nil;
    for(PGElementNode *node in [PGElementNode flattenedNodes:nodes])
        if([node.type isEqual:@"TextView"]) { input = node; break; }
    IRCheck(input != nil && input.hitTest == nil, @"source input has unknown actual hit routing, not positive hit-test evidence");
    PGOperate *operate = [PGOperate clickOnNode:input]; operate.act = @"TYPE"; operate.text = @"bounded input";
    if(input.identifier.length) operate.queryIdentifier = input.identifier;
    if(resolveElement && input.identifier.length)
    {
        XCUIElement *live = [XCUIElement new]; live.exists = YES; live.elementType = XCUIElementTypeTextView;
        live.identifier = input.identifier; live.label = input.label; live.enabled = YES;
        live.frame = CGRectMake(input.rect.left, input.rect.top, input.rect.width, input.rect.height);
        PGTestElements = @[live];
    }
    PGTestSnapshotNodes = nodes;
    return IRRunOperate(app, nodes, operate, resolveElement, expectedFocus);
}
static void IRFocusBlocked(NSDictionary *run)
{
    IRCheck([run[@"result"] integerValue] == PGOperateResultSkipped && PGTestTextCount == 0 && [run[@"failures"] integerValue] == 0,
        @"ambiguous focus source must be skipped with zero tap/text, not declared successful or a keyboard transport failure");
    IRCheck([IREvent(run, @"action_blocked")[@"reason"] isEqual:@"input_focus_covered"],
        @"real Player must report its source-focus denial");
    IRCheck(![IREvent(run, @"action_end")[@"injection_attempted"] boolValue], @"rejected focus must not claim attempted injection");
}
static void IRDiagnosticFailure(NSDictionary *run, NSString *phase)
{
    NSDictionary *diagnostic = IREvent(run, @"input_readiness");
    IRCheck([diagnostic[@"reason"] isEqual:@"readiness_query_failed"] && [diagnostic[@"phase"] isEqual:phase],
        @"a real query exception needs readiness diagnostics without changing its original failure phase");
    IRCheck([diagnostic[@"execution_id"] isEqual:IREvent(run, @"action_end")[@"execution_id"]],
        @"readiness exception diagnostic must use canonical Player execution_id");
}
// IR-R1 independent-audit.json geometry_counterexample: the only before/after
// difference is Image rect86x86 ->354x350. Actual ImageGate must establish the
// classification precondition; this fixture does not implement that policy.
static NSArray *IRImageSource(BOOL enlarged)
{
    PGElementNode *input = IRNode(@"TextView", @"field", @"", NO);
    input.rect = (PGElementRect){29, 702, 344, 122};
    PGElementNode *image = IRNode(@"Image", @"asset", @"", YES);
    image.rect = enlarged ? (PGElementRect){20, 160, 354, 350} : (PGElementRect){17, 123, 86, 86};
    PGElementNode *close = IRNode(@"Button", @"exit", @"Close", YES); close.rect = (PGElementRect){20, 80, 40, 40};
    PGElementNode *counter = IRNode(@"StaticText", @"counter", @"1/2", NO); counter.rect = (PGElementRect){180, 800, 42, 20};
    return @[input, image, close, counter];
}
static PGStepScreen *IRImageScreen(NSArray *nodes, uint64_t fingerprint)
{
    PGStepScreen *screen = [PGStepScreen new]; screen.nodes = nodes; screen.usePoints = YES;
    screen.screenSize = CGSizeMake(390, 844); screen.pixelSize = screen.screenSize;
    screen.fingerprint = fingerprint; screen.source = @"snapshot"; screen.hierarchyInspected = YES;
    return screen;
}
static void IRSuccess(NSDictionary *run, PGIRApplication *app, NSInteger waits)
{
    IRCheck([run[@"result"] integerValue] == PGOperateResultSuccess && [run[@"failures"] integerValue] == 0,
        @"a verified delayed-ready keyboard must complete the real TYPE successfully");
    IRCheck(PGTestTextCount == 1 && app.fixtureKeyboard.waits == waits, @"exactly one text injection after the expected readiness wait");
    IRCheck([IREvent(run, @"action_end")[@"result"] isEqual:@"success"], @"real action_end must report success");
}
static void IRFailure(NSDictionary *run, NSString *phase)
{
    IRCheck([run[@"result"] integerValue] == PGOperateResultExecutionFailed && [run[@"failures"] integerValue] == 1,
        @"an actual unresolved transport failure must count once");
    IRCheck([IREvent(run, @"action_end")[@"result"] isEqual:@"execution_failed"] &&
        [IREvent(run, @"action_end")[@"timing"][@"failure_phase"] isEqual:phase], @"failure must preserve its actual phase in the real action_end");
}

NSArray<NSDictionary *> *PGInputReadinessScenarios(void)
{
    NSMutableArray *results = [NSMutableArray array];
    void (^scenario)(NSString *, void (^)(PGIRApplication *, NSArray *)) = ^(NSString *name, void (^body)(PGIRApplication *, NSArray *)) {
        PGResetTestTransport(); PGIREvidence = [NSMutableDictionary dictionary];
        NSArray *source = IRSource(); PGTestSnapshotNodes = IRSource();
        PGIRApplication *app = [PGIRApplication new];
        @try { body(app, source); [results addObject:@{@"name": name, @"passed": @YES, @"evidence": [PGIREvidence copy]}]; }
        @catch(NSException *exception) { [results addObject:@{@"name": name, @"passed": @NO, @"reason": exception.reason ?: @"exception", @"evidence": [PGIREvidence copy]}]; }
        @finally { PGIREvidence = nil; PGResetTestTransport(); }
    };
    scenario(@"input_readiness_immediate_keeps_original_type", ^(PGIRApplication *app, NSArray *source) {
        app.fixtureKeyboard.initiallyReady = YES; IRSuccess(IRRun(app, source, NO, 1), app, 0);
    });
    scenario(@"input_readiness_blank_textview_model_first_wait_ready", ^(PGIRApplication *app, NSArray *source) {
        app.fixtureKeyboard.readyOnWait = 1; IRSuccess(IRRun(app, source, YES, 1), app, 1);
    });
    scenario(@"input_readiness_second_wait_ready_without_retap", ^(PGIRApplication *app, NSArray *source) {
        app.fixtureKeyboard.readyOnWait = 2; IRSuccess(IRRun(app, source, NO, 1), app, 2);
    });
    scenario(@"input_readiness_input_value_and_sibling_order_are_not_page_change", ^(PGIRApplication *app, NSArray *source) {
        app.fixtureKeyboard.readyOnWait = 1;
        app.fixtureKeyboard.onWait = ^(NSInteger attempt) {
            NSArray *fresh = IRSource(); ((PGElementNode *)fresh[0]).value = @"draft";
            PGTestSnapshotNodes = @[fresh[1], fresh[0]];
        };
        IRSuccess(IRRun(app, source, NO, 1), app, 1);
    });
    for(NSString *identifier in @[@"dictation", @"business-control"])
    {
        scenario([@"input_readiness_unowned_auxiliary_cancels_" stringByAppendingString:identifier], ^(PGIRApplication *app, NSArray *unused) {
            // Exact retained-snapshot delta from actual UIKit run
            // run-1793585603206324000. It proves a new normalized node, not
            // its keyboard ownership. A familiar ID may never grant input.
            PGElementNode *field = IRNode(@"TextView", @"input.field", @"", YES);
            field.clickable = NO; field.rect = (PGElementRect){29,270,344,122};
            PGElementNode *heading = IRNode(@"StaticText", @"input.heading", @"Local input observation", NO);
            heading.rect = (PGElementRect){24,100,340,50};
            NSArray *nodes = @[heading,field]; PGTestSnapshotNodes = nodes;
            PGElementNode *extra = IRNode(@"Button", identifier, [identifier isEqual:@"dictation"] ? @"Dictate" : @"Continue", YES);
            extra.enabled = @NO; extra.rect = (PGElementRect){325,805,68,68};
            app.fixtureKeyboard.readyOnWait = 1;
            app.fixtureKeyboard.onWait = ^(NSInteger attempt) { PGTestSnapshotNodes = [nodes arrayByAddingObject:extra]; };
            PGOperate *operate = [PGOperate clickOnNode:field]; operate.act = @"TYPE"; operate.text = @"42";
            PGIREvidence[@"origin"] = @{@"run":@"run-1793585603206324000", @"transport_reconstruction":@YES,
                @"new_node_identifier":identifier, @"keyboard_ownership":@"unknown", @"source_counts":@[@2,@3]};
            NSDictionary *run = IRRunOperate(app, nodes, operate, NO, 1);
            IRCheck([run[@"result"] integerValue] == PGOperateResultSkipped && PGTestTextCount == 0 &&
                app.fixtureKeyboard.waits == 1 && [run[@"failures"] integerValue] == 0,
                @"an unowned new disabled control must cancel even when keyboard wait reports ready");
            IRCheck([IREvent(run,@"input_readiness")[@"reason"] isEqual:@"source_changed"],
                @"real source-change reason must be retained; do not whitelist keyboard-looking labels or IDs");
        });
    }
    scenario(@"input_readiness_permanently_absent_keyboard_still_fails_once", ^(PGIRApplication *app, NSArray *source) {
        NSDictionary *run = IRRun(app, source, NO, 1); IRFailure(run, @"keyboard_query");
        IRCheck(PGTestTextCount == 0 && app.fixtureKeyboard.waits == 4 && PGTestUptime - 100 <= 1.0001,
            @"unavailable keyboard must have four bounded waits, no text and no hidden retries");
    });
    scenario(@"input_readiness_ownership_lost_before_wait", ^(PGIRApplication *app, NSArray *source) {
        __weak PGIRApplication *weak = app;
        app.fixtureKeyboard.onInitialQuery = ^{ weak.state = XCUIApplicationStateRunningBackground; };
        NSDictionary *run = IRRun(app, source, NO, 1);
        IRCheck([run[@"result"] integerValue] != PGOperateResultSuccess && PGTestTextCount == 0 && app.fixtureKeyboard.waits == 0,
            @"ownership must be checked before any wait");
    });
    scenario(@"input_readiness_ownership_lost_during_ready_wait", ^(PGIRApplication *app, NSArray *source) {
        __weak PGIRApplication *weak = app; app.fixtureKeyboard.readyOnWait = 1;
        app.fixtureKeyboard.onWait = ^(NSInteger attempt) { weak.state = XCUIApplicationStateRunningBackground; };
        NSDictionary *run = IRRun(app, source, NO, 1);
        IRCheck([run[@"result"] integerValue] == PGOperateResultSkipped && PGTestTextCount == 0 && app.fixtureKeyboard.waits == 1,
            @"a ready keyboard never overrides ownership lost during the wait");
    });
    for(NSString *kind in @[@"ad", @"paywall", @"outside", @"duplicate", @"navigation_shell", @"unreadable", @"disabled", @"noninput_value", @"label_changed"])
    {
        scenario([@"input_readiness_fresh_source_cancels_" stringByAppendingString:kind], ^(PGIRApplication *app, NSArray *source) {
            app.fixtureKeyboard.readyOnWait = 1;
            app.fixtureKeyboard.onWait = ^(NSInteger attempt) {
                NSArray *fresh = IRSource();
                if([kind isEqual:@"outside"]) PGTestSnapshotOutside = YES;
                else if([kind isEqual:@"unreadable"]) PGTestSnapshotFailure = @"unreadable current source";
                else if([kind isEqual:@"navigation_shell"]) fresh = @[IRNode(@"NavigationBar", @"nav", @"Notes", NO)];
                else if([kind isEqual:@"duplicate"]) fresh = @[fresh[0], IRNode(@"TextView", @"", @"", YES), fresh[1]];
                else if([kind isEqual:@"disabled"]) ((PGElementNode *)fresh[0]).enabled = @NO;
                else if([kind isEqual:@"noninput_value"]) ((PGElementNode *)fresh[1]).value = @"new value";
                else if([kind isEqual:@"label_changed"]) ((PGElementNode *)fresh[1]).label = @"Different content";
                else fresh = [fresh arrayByAddingObject:IRNode(@"Button", @"new-control", [kind isEqual:@"ad"] ? @"Sponsored" : @"Subscribe $9.99", YES)];
                PGTestSnapshotNodes = fresh;
            };
            NSDictionary *run = IRRun(app, source, NO, 1);
            if([kind isEqual:@"unreadable"])
            {
                IRFailure(run, @"input_source_query");
                IRDiagnosticFailure(run, @"input_source_query");
                IRCheck(PGTestTextCount == 0 && app.fixtureKeyboard.waits == 1,
                    @"unreadable snapshot is a real query failure, without text or another focus");
                return;
            }
            IRCheck([run[@"result"] integerValue] == PGOperateResultSkipped && PGTestTextCount == 0 && app.fixtureKeyboard.waits == 1,
                @"changed, outside or unverified current semantic source must cancel before text even when keyboard becomes ready");
        });
    }
    scenario(@"input_readiness_duplicate_original_target_is_not_wait_eligible", ^(PGIRApplication *app, NSArray *source) {
        NSArray *duplicate = @[source[0], IRNode(@"TextView", @"", @"", YES), source[1]]; PGTestSnapshotNodes = duplicate;
        app.fixtureKeyboard.readyOnWait = 1;
        NSDictionary *run = IRRun(app, duplicate, NO, 1);
        IRCheck([run[@"result"] integerValue] != PGOperateResultSuccess && PGTestTextCount == 0 && app.fixtureKeyboard.waits == 0,
            @"ambiguous original semantic input cannot acquire wait eligibility");
    });
    scenario(@"input_readiness_focus_only_without_source_preserves_failure", ^(PGIRApplication *app, NSArray *source) {
        PGTestSnapshotNodes = @[]; app.fixtureKeyboard.readyOnWait = 1;
        NSDictionary *run = IRRun(app, @[], NO, 1); IRFailure(run, @"keyboard_query");
        IRCheck(PGTestTextCount == 0 && app.fixtureKeyboard.waits == 0, @"focus-only command without semantic source must not wait or type");
    });
    scenario(@"input_readiness_wait_exception_is_keyboard_query_failure", ^(PGIRApplication *app, NSArray *source) {
        app.fixtureKeyboard.throwWait = YES;
        NSDictionary *run = IRRun(app, source, NO, 1); IRFailure(run, @"keyboard_query");
        IRDiagnosticFailure(run, @"keyboard_query");
        IRCheck(PGTestTextCount == 0 && app.fixtureKeyboard.waits == 1, @"throwing device wait must fail once without text");
    });
    scenario(@"input_readiness_immediate_text_exception_is_real_inject_text_failure", ^(PGIRApplication *app, NSArray *source) {
        app.fixtureKeyboard.initiallyReady = YES; app.throwText = YES;
        NSDictionary *run = IRRun(app, source, NO, 1); IRFailure(run, @"inject_text");
        IRCheck(PGTestTextCount == 1 && app.fixtureKeyboard.waits == 0, @"immediate text exception must not be relabelled as readiness");
    });
    scenario(@"input_readiness_delayed_text_exception_is_real_inject_text_failure", ^(PGIRApplication *app, NSArray *source) {
        app.fixtureKeyboard.readyOnWait = 1; app.throwText = YES;
        NSDictionary *run = IRRun(app, source, NO, 1); IRFailure(run, @"inject_text");
        IRCheck(PGTestTextCount == 1 && app.fixtureKeyboard.waits == 1, @"delayed readiness must not hide a real text exception");
    });
    scenario(@"input_readiness_slow_ready_wait_exhausts_wall_budget", ^(PGIRApplication *app, NSArray *source) {
        app.fixtureKeyboard.readyOnWait = 1; app.fixtureKeyboard.waitAdvance = 1.1;
        NSDictionary *run = IRRun(app, source, NO, 1);
        IRCheck([run[@"result"] integerValue] == PGOperateResultSkipped && PGTestTextCount == 0 && app.fixtureKeyboard.waits == 1,
            @"late true from the real wait boundary must not permit text after1s");
    });
    scenario(@"input_readiness_inject_text_diagnostic_exhausts_final_wall_budget", ^(PGIRApplication *app, NSArray *source) {
        app.fixtureKeyboard.readyOnWait = 1; app.diagnosticTextDelay = 1.1;
        NSDictionary *run = IRRun(app, source, NO, 1);
        IRCheck([run[@"result"] integerValue] == PGOperateResultSkipped && PGTestTextCount == 0 &&
            app.fixtureKeyboard.waits == 1 && app.diagnosticTextCallbacks == 1,
            @"real inject_text diagnostic callback may expire budget; final check must prevent text without another focus");
    });
    scenario(@"input_readiness_slow_missing_keyboard_remains_real_failure", ^(PGIRApplication *app, NSArray *source) {
        PGTestQueryMillis = 600;
        NSDictionary *run = IRRun(app, source, NO, 1); IRFailure(run, @"keyboard_query");
        IRCheck(PGTestTextCount == 0 && app.fixtureKeyboard.waits == 1,
            @"slow missing-keyboard observations must not conceal the execution failure as cancellation");
    });
    scenario(@"input_readiness_ready_at_deadline_cannot_type", ^(PGIRApplication *app, NSArray *source) {
        app.fixtureKeyboard.readyOnWait = 1; app.fixtureKeyboard.waitAdvance = 1.0;
        NSDictionary *run = IRRun(app, source, NO, 1);
        IRCheck([run[@"result"] integerValue] == PGOperateResultSkipped && PGTestTextCount == 0,
            @"readiness exactly at the deadline is expired too");
    });
    for(NSString *variant in @[@"original", @"floating_button", @"large_button", @"disabled", @"invisible", @"clickable_only", @"interactive_only", @"sibling_cell", @"fake_path_container"])
    {
        scenario([@"input_focus_covered_" stringByAppendingString:variant], ^(PGIRApplication *app, NSArray *source) {
            app.fixtureKeyboard.initiallyReady = YES;
            NSArray *nodes = IRFocusSource(variant, NO);
            if([variant isEqual:@"sibling_cell"] || [variant isEqual:@"fake_path_container"])
            {
                PGElementNode *sibling = nodes[1];
                IRCheck(nodes.count == 2 && sibling.children.count == 0,
                    @"large covering sibling must have no actual source descendant");
                if([variant isEqual:@"fake_path_container"])
                    IRCheck([((PGElementNode *)nodes[0]).path hasPrefix:sibling.path],
                        @"negative fixture must really contain the misleading path prefix");
                PGIREvidence[@"ancestry_precondition"] = @{@"actual_descendant": @NO,
                    @"misleading_path_prefix": @([variant isEqual:@"fake_path_container"])};
            }
            PGIREvidence[@"recorded_geometry"] = @{@"source_rect": @[@29, @702, @344, @122], @"original_cover_rect": @[@25, @763, @351, @51], @"focus_point": @[@201, @763], @"actual_route": @"unknown"};
            IRFocusBlocked(IRFocusRun(app, nodes, YES, 0));
        });
    }
    scenario(@"input_focus_covered_coordinate_only_path", ^(PGIRApplication *app, NSArray *source) {
        app.fixtureKeyboard.initiallyReady = YES;
        IRFocusBlocked(IRFocusRun(app, IRFocusSource(@"original", NO), NO, 0));
    });
    scenario(@"input_focus_covered_real_binding_path", ^(PGIRApplication *app, NSArray *source) {
        app.fixtureKeyboard.initiallyReady = YES;
        NSDictionary *run = IRFocusRun(app, IRFocusSource(@"original", YES), YES, 0);
        IRFocusBlocked(run);
        IRCheck([IREvent(run, @"target_binding")[@"result"] isEqual:@"verified"] && PGTestQueryCount > 0,
            @"bound-path rejection must follow actual binding, not skip a simulated binding decision");
    });
    for(NSString *variant in @[@"moved", @"parent"])
    {
        scenario([@"input_focus_clear_" stringByAppendingString:variant], ^(PGIRApplication *app, NSArray *source) {
            app.fixtureKeyboard.initiallyReady = YES;
            NSArray *nodes = IRFocusSource(variant, NO);
            if([variant isEqual:@"parent"])
            {
                PGElementNode *parent = nodes[0], *input = parent.children.firstObject;
                IRCheck(nodes.count == 1 && parent.children.count == 1 && [input.type isEqual:@"TextView"] &&
                    [[PGElementNode flattenedNodes:nodes] indexOfObjectIdenticalTo:input] != NSNotFound,
                    @"parent exemption positive requires the same actual source object as a real child");
                PGIREvidence[@"ancestry_precondition"] = @{@"actual_descendant": @YES, @"same_source_object": @YES};
            }
            IRSuccess(IRFocusRun(app, nodes, YES, 1), app, 0);
        });
    }
    scenario(@"input_focus_clear_real_binding_path", ^(PGIRApplication *app, NSArray *source) {
        app.fixtureKeyboard.initiallyReady = YES;
        NSDictionary *run = IRFocusRun(app, IRFocusSource(@"moved", YES), YES, 1);
        IRSuccess(run, app, 0);
        IRCheck([IREvent(run, @"target_binding")[@"result"] isEqual:@"verified"] && PGTestQueryCount > 0,
            @"named clear target must execute through the actual binding path");
    });
    scenario(@"input_readiness_real_image_gate_geometry_change_cancels_text", ^(PGIRApplication *app, NSArray *source) {
        NSArray *before = IRImageSource(NO), *after = IRImageSource(YES);
        PGImageGate *gate = [PGImageGate new];
        PGOverlayDecision *ordinary = [gate decisionForScreen:IRImageScreen(before, 4001) application:app];
        PGOverlayDecision *protected = [gate decisionForScreen:IRImageScreen(after, 4002) application:app];
        PGIREvidence[@"real_image_gate"] = @{@"before_action": @(ordinary.action), @"after_action": @(protected.action),
            @"after_scene": protected.outcomeScene ?: @"", @"before_image_rect": @[@17, @123, @86, @86],
            @"after_image_rect": @[@20, @160, @354, @350], @"fresh_source_switches": @1};
        IRCheck(ordinary.action == PGOverlayActionNone && protected.action == PGOverlayActionOperate &&
            [protected.outcomeScene isEqual:@"image_preview"], @"actual ImageGate must prove ordinary-before/protected-after solely from geometry");
        app.fixtureKeyboard.readyOnWait = 1;
        app.fixtureKeyboard.onWait = ^(NSInteger attempt) { PGTestSnapshotNodes = after; };
        PGOperate *operate = [PGOperate clickOnNode:before[0]]; operate.act = @"TYPE"; operate.text = @"bounded input";
        PGTestSnapshotNodes = before;
        NSDictionary *run = IRRunOperate(app, before, operate, NO, 1);
        IRCheck(![PGIREvidence[@"policy_protected_at_end"] boolValue] && [IREvent(run, @"action_end")[@"scene"] isEqual:@"ordinary"],
            @"retain original ordinary policy; never fake a protection permit change to pass this test");
        IRCheck([run[@"result"] integerValue] == PGOperateResultSkipped && app.fixtureKeyboard.waits == 1 && PGTestTextCount == 0,
            @"real ready-after-wait on now-protected geometry must cancel text; old readiness implementation incorrectly types here");
    });
    scenario(@"input_readiness_initial_keyboard_query_exception_is_diagnosed", ^(PGIRApplication *app, NSArray *source) {
        app.fixtureKeyboard.throwQuery = YES;
        NSDictionary *run = IRRun(app, source, NO, 1); IRFailure(run, @"keyboard_query");
        IRDiagnosticFailure(run, @"keyboard_query");
        IRCheck(app.fixtureKeyboard.waits == 0 && PGTestTextCount == 0, @"initial exists exception must not start a wait or text injection");
    });
    return results;
}
