#import "external_feedback_scenarios.h"
#import "PGExplorationFeedback.h"
#import "PGActionOutcomeMemory.h"
#import "PGObservationTrace.h"
#import "PGModel.h"
#import "PGAppWatch.h"

// Typed dispatch to real implementations, never test substitutes for new policy.
@protocol PGExternalReceiptPlayer
+ (PGOperateResult)traceOperate:(PGOperate *)operate nodes:(NSArray *)nodes inApp:(XCUIApplication *)app
    cases:(PGCaseSchedule *)cases log:(PGEventLog *)log timeoutMillis:(NSInteger)timeout resolveElement:(BOOL)resolve
    screen:(CGSize)screen policy:(PGExecutionPolicy *)policy receipt:(id __autoreleasing *)receipt;
@end
@interface PGExplorationFeedback (PGExternalFeedbackContract)
- (void)noteExecution:(PGOperate *)operate result:(PGOperateResult)result screen:(PGStepScreen *)screen receipt:(id)receipt;
- (void)observeForeground:(PGForegroundWatch)process state:(XCUIApplicationState)state recovery:(PGAppWatchRecovery)recovery;
- (void)holdForRecoveryVerification;
@end
@interface PGActionOutcomeMemory (PGRecordedExternalContract)
- (instancetype)initWithCapacity:(NSUInteger)capacity clock:(NSTimeInterval (^)(void))clock;
- (void)noteExecution:(PGOperate *)operate succeeded:(BOOL)succeeded sourceNodes:(NSArray *)nodes executionID:(NSString *)executionID;
- (BOOL)observeExternalProcess;
@end
static void Check(BOOL condition, NSString *reason)
{
    if(!condition) @throw [NSException exceptionWithName:@"ExternalFeedbackScenario" reason:reason userInfo:nil];
}
static void Reset(void)
{
    PGTestTapCount = 0; PGTestTextCount = 0; PGTestQueryMillis = 0; PGTestInjectionMillis = 0; PGTestTextMillis = 0;
    PGTestStateReadCount = 0; PGTestFailStateRead = 0; PGTestBackgroundOnStateRead = 0;
    PGTestInjectionFailures = 0; PGTestQueryFailures = 0; PGTestSnapshotFailure = nil; PGTestLifecycleFailure = nil;
    PGTestInjectionPoints = [NSMutableArray array]; PGTestTypedTexts = [NSMutableArray array]; PGTestElements = @[];
}
static PGStepScreen *Screen(void)
{
    NSMutableArray *nodes = [NSMutableArray array];
    for(NSUInteger i = 0; i < 3; i++)
    {
        PGElementNode *node = [PGElementNode new]; node.type = i == 2 ? @"TextField" : @"Button";
        node.identifier = @[@"external.entry", @"ordinary.entry", @"field"][i]; node.label = node.identifier; node.value = @"";
        node.rect = (PGElementRect){20 + (NSInteger)i * 120, 200, 100, 44};
        node.visible = YES; node.clickable = YES; node.interactive = YES; node.path = node.identifier; node.children = @[];
        [nodes addObject:node];
    }
    PGStepScreen *screen = [PGStepScreen new]; screen.nodes = nodes; screen.activity = @"Example.Origin";
    screen.usePoints = YES; screen.hierarchyInspected = YES; screen.source = @"snapshot"; screen.screenSize = CGSizeMake(390, 844);
    return screen;
}
static void Observe(PGExplorationFeedback *feedback, PGStepScreen *screen)
{
    [feedback beginStep]; [feedback observeScreen:screen]; [feedback finishStep];
}
static PGOperateResult Execute(PGExplorationFeedback *feedback, PGOperate *operate, PGStepScreen *screen,
    XCUIApplication *app, PGExecutionPolicy *policy, PGEventLog *log, BOOL receiptEnabled)
{
    PGTargetReadinessStatus readiness=[feedback prepareOperate:operate screen:screen];
    if(readiness==PGTargetReadinessWait)
    {
        [feedback finishStep];[feedback beginStep];[feedback observeScreen:screen];
        readiness=[feedback prepareOperate:operate screen:screen];
    }
    Check(readiness==PGTargetReadinessReady,@"External-return inputs must pass actual current preparation before transport");
    PGTestSnapshotNodes=screen.nodes;
    id receipt = nil; PGOperateResult result;
    if(receiptEnabled && [PGOperatePlayer respondsToSelector:@selector(traceOperate:nodes:inApp:cases:log:timeoutMillis:resolveElement:screen:policy:receipt:)])
        result = [(Class<PGExternalReceiptPlayer>)PGOperatePlayer.class traceOperate:operate nodes:screen.nodes inApp:app cases:nil log:log
            timeoutMillis:8000 resolveElement:NO screen:screen.screenSize policy:policy receipt:&receipt];
    else result = [PGOperatePlayer traceOperate:operate nodes:screen.nodes inApp:app cases:nil log:log timeoutMillis:8000
        resolveElement:NO screen:screen.screenSize policy:policy];
    if([feedback respondsToSelector:@selector(noteExecution:result:screen:receipt:)])
        [feedback noteExecution:operate result:result screen:screen receipt:receipt];
    else [feedback noteExecution:operate result:result screen:screen];
    return result;
}
static void Process(PGExplorationFeedback *feedback, PGForegroundWatch process, XCUIApplicationState state, PGAppWatchRecovery recovery)
{
    [feedback beginStep];
    if([feedback respondsToSelector:@selector(observeForeground:state:recovery:)]) [feedback observeForeground:process state:state recovery:recovery];
    [feedback finishStep];
}
static NSArray *Events(PGEventLog *log, NSString *stage)
{
    [log finish]; NSMutableArray *found = [NSMutableArray array];
    NSString *text = [NSString stringWithContentsOfFile:log.filePath encoding:NSUTF8StringEncoding error:NULL];
    for(NSString *line in [text componentsSeparatedByString:@"\n"])
    {
        NSDictionary *event = line.length ? [NSJSONSerialization JSONObjectWithData:[line dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL] : nil;
        if([event[@"event_type"] isEqual:@"exploration_outcome"] && [event[@"stage"] isEqual:stage]) [found addObject:event];
    }
    return found;
}
NSArray<NSDictionary *> *PGExternalFeedbackScenarios(void)
{
    NSMutableArray *results = [NSMutableArray array];
    void (^scenario)(NSString *, void (^)(void)) = ^(NSString *name, void (^body)(void)) {
        Reset();
        @try { body(); [results addObject:@{@"name":name, @"passed":@YES}]; }
        @catch(NSException *exception) { [results addObject:@{@"name":name, @"passed":@NO, @"reason":exception.reason ?: @"unknown"}]; }
    };
    for(NSString *boundary in @[@"zero_injection", @"direct_process", @"partial_type", @"gesture", @"unknown", @"restart", @"not_running", @"preemption", @"unreadable", @"missing_receipt"])
        scenario([@"external_feedback_same_application_" stringByAppendingString:boundary], ^{
            NSString *folder = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
            PGEventLog *log = [[PGEventLog alloc] initWithDirectory:folder];
            @try
            {
                PGModel *model = [PGModel new]; model.skipRestart = YES;
                PGExplorationFeedback *feedback = [[PGExplorationFeedback alloc] initWithModel:model log:log];
                PGStepScreen *screen = Screen(); XCUIApplication *app = [XCUIApplication new]; app.state = XCUIApplicationStateRunningForeground;
                XCUIElement *keyboard = [XCUIElement new]; keyboard.exists = YES;
                app.keyboards = [XCUIElementQuery new]; app.keyboards.allElementsBoundByIndex = @[keyboard];
                PGExecutionPolicy *policy = [[PGExecutionPolicy alloc] initWithAllowsRestart:YES];
                PGAppWatch *watch = [[PGAppWatch alloc] initWithPolicy:policy];
                [feedback beginStep]; [feedback observeScreen:screen];
                model.selector.target = @"external.entry";
                PGOperate *entry = [model operateForNodes:screen.nodes activity:screen.activity]; model.selector.target = nil;
                Check(Execute(feedback, entry, screen, app, policy, log, ![boundary isEqual:@"missing_receipt"]) == PGOperateResultSuccess, @"origin must really execute through the production player");
                [feedback finishStep]; Observe(feedback, screen); // One early, unchanged post-action frame.
                Check(PGTestTapCount == 1, @"source must have one actual injected touch");
                if([boundary isEqual:@"partial_type"] || [boundary isEqual:@"gesture"])
                {
                    [feedback beginStep]; [feedback observeScreen:screen];
                    PGOperate *next = [PGOperate clickOnNode:screen.nodes[2]];
                    next.act = [boundary isEqual:@"partial_type"] ? @"TYPE" : @"SWIPE_UP"; next.text = @"fixture";
                    if([boundary isEqual:@"partial_type"]) { PGTestStateReadCount = 0; PGTestBackgroundOnStateRead = 3; }
                    PGOperateResult result = Execute(feedback, next, screen, app, policy, log, YES);
                    Check(result == ([boundary isEqual:@"partial_type"] ? PGOperateResultSkipped : PGOperateResultSuccess), @"intervening production result differs from fixture");
                    if([boundary isEqual:@"partial_type"]) Check(PGTestTapCount == 2 && PGTestTextCount == 0, @"Skipped TYPE must include its focus touch but no text");
                    [feedback finishStep]; PGTestBackgroundOnStateRead = 0;
                }
                app.state = XCUIApplicationStateRunningBackground;
                if([boundary isEqual:@"zero_injection"])
                {
                    [feedback beginStep]; [feedback observeScreen:screen];
                    NSInteger before = PGTestTapCount;
                    Check(Execute(feedback, [PGOperate clickOnNode:screen.nodes[1]], screen, app, policy, log, YES) == PGOperateResultSkipped && PGTestTapCount == before,
                          @"foreground denial must be zero injection");
                    [feedback finishStep];
                }
                PGForegroundWatch process = [watch considerProcess:app allowsRestart:NO];
                Check(process == PGForegroundWatchWait && watch.lastState == XCUIApplicationStateRunningBackground, @"same app watch must establish known background without exploring it");
                Process(feedback, process, watch.lastState, watch.lastRecovery);
                if([boundary isEqual:@"unknown"]) Process(feedback, PGForegroundWatchWait, XCUIApplicationStateUnknown, PGAppWatchRecoveryNone);
                if([boundary isEqual:@"restart"]) Process(feedback, PGForegroundWatchReturn, XCUIApplicationStateRunningBackground, PGAppWatchRecoveryRestart);
                if([boundary isEqual:@"not_running"]) Process(feedback, PGForegroundWatchWait, XCUIApplicationStateNotRunning, PGAppWatchRecoveryNone);
                if([boundary isEqual:@"preemption"]) [feedback interrupt];
                [app activate]; // Transport return only; this must not settle an outcome.
                Check(Events(log, @"protected_return").count == 0, @"ACTIVATE return cannot prove source-page recovery");
                Process(feedback, PGForegroundWatchReturn, XCUIApplicationStateRunningBackground, PGAppWatchRecoveryRelaunch);
                [feedback beginStep];
                if([feedback respondsToSelector:@selector(holdForRecoveryVerification)]) [feedback holdForRecoveryVerification];
                [feedback finishStep];
                if([boundary isEqual:@"unreadable"]) { screen.hierarchyUnread = YES; Observe(feedback, screen); screen.hierarchyUnread = NO; }
                Observe(feedback, screen);
                BOOL expected = [@[@"zero_injection", @"direct_process"] containsObject:boundary];
                Check(model.selector.nodeEligibility(screen.nodes[0]) != expected, @"known return must cool only a valid source with no intervening injection");
                Check(model.selector.nodeEligibility(screen.nodes[1]), @"other ordinary entrance must remain reachable");
                Check(Events(log, @"protected_return").count == (expected ? 1 : 0), @"external association was lost or fabricated");
                Check(Events(log, @"observed_progress").count == 0 && model.graph.transitions.count == 0, @"outside return must not reward progress or learn an ordinary edge");
                Check(feedback.pendingOperate == nil, @"retaining an external origin must never retain a queued tap");
            }
            @finally { [log finish]; [[NSFileManager defaultManager] removeItemAtPath:folder error:NULL]; }
        });
    scenario(@"external_memory_intervening_execution_without_observation_clears_origin", ^{
        PGStepScreen *screen = Screen();
        PGActionOutcomeMemory *memory = [[PGActionOutcomeMemory alloc] initWithCapacity:128];
        [memory observeNodes:screen.nodes activity:screen.activity readable:YES];
        [memory noteExecution:[PGOperate clickOnNode:screen.nodes[0]] succeeded:YES sourceNodes:screen.nodes];
        Check([memory observeExternalProcess], @"source must establish an actual external-return token");
        // The recorder is a public boundary: even without a fresh observation,
        // a subsequent mutation must invalidate the previous execution's token.
        [memory noteExecution:[PGOperate clickOnNode:screen.nodes[1]] succeeded:YES sourceNodes:screen.nodes];
        [memory observeNodes:screen.nodes activity:screen.activity readable:YES];
        NSArray *returns = [[memory drainEvents] filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"stage == %@", @"protected_return"]];
        Check(returns.count == 0 && ![memory shouldAvoidNode:screen.nodes[0]], @"intervening execution cannot inherit the preceding external origin");
    });
    NSString *path = NSProcessInfo.processInfo.environment[@"PEREGRINE_EXTERNAL_FIXTURE"];
    NSDictionary *fixture = path.length ? [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:path] options:0 error:NULL] : nil;
    for(NSDictionary *episode in fixture[@"episodes"])
        scenario([NSString stringWithFormat:@"external_recorded_E%@_actual_source_and_return", episode[@"source_action_end_sequence"]], ^{
            NSDictionary *request = episode[@"execution"][@"payload"], *completed = episode[@"completed"];
            PGStepScreen *source = [PGObservationTrace screenFromFrame:request[@"frame"] error:NULL];
            PGStepScreen *returned = [PGObservationTrace screenFromFrame:episode[@"returned_capture"][@"payload"][@"frame"] error:NULL];
            Check(source.nodes.count > 0 && returned.nodes.count > 0, @"strict production decoder must accept unmodified real frames");
            // Capture and execution frames predate PGTestRun's activity fallback.
            // Bind scope to the separately recorded action/recovery facts; never
            // manufacture a controller or alter the archived normalized nodes.
            NSString *activity = episode[@"source_action_start"][@"payload"][@"activity"];
            NSDictionary *returnFact = episode[@"returned_observation"][@"payload"];
            Check(activity.length > 0 && [returnFact[@"activity"] isEqual:activity] &&
                  [returnFact[@"observation_id"] isEqual:returned.observationID] && [returnFact[@"fresh"] boolValue] &&
                  [returnFact[@"foreground"] boolValue] && [returnFact[@"readable"] boolValue], @"real source/return facts must establish the same readable ordinary scope");
            PGOperate *operate = [PGOperate operateFromDictionary:@{@"act": request[@"operate"][@"act"], @"pos":request[@"operate"][@"pos"], @"text":request[@"operate"][@"text"]}];
            operate.queryText = request[@"operate"][@"queryText"] == NSNull.null ? nil : request[@"operate"][@"queryText"];
            __block NSTimeInterval now = [completed[@"uptime"] doubleValue];
            PGActionOutcomeMemory *memory = [PGActionOutcomeMemory alloc];
            if([memory respondsToSelector:@selector(initWithCapacity:clock:)]) memory = [memory initWithCapacity:128 clock:^{return now;}];
            else memory = [memory initWithCapacity:128];
            [memory observeNodes:source.nodes activity:activity readable:YES];
            if([memory respondsToSelector:@selector(noteExecution:succeeded:sourceNodes:executionID:)])
                [memory noteExecution:operate succeeded:YES sourceNodes:source.nodes executionID:request[@"execution_id"]];
            else [memory noteExecution:operate succeeded:YES sourceNodes:source.nodes];
            [memory observeNodes:source.nodes activity:activity readable:YES];
            for(NSDictionary *record in episode[@"intervening"])
                if([record[@"kind"] isEqual:@"event"] && [record[@"payload"][@"event_type"] isEqual:@"action_phase"])
                    Check(![@[@"inject_gesture", @"inject_text", @"app_lifecycle", @"open_url"] containsObject:record[@"payload"][@"phase"]], @"historical skipped action must have no recorded injection attempt");
            now = [episode[@"first_background"][@"uptime"] doubleValue];
            if([memory respondsToSelector:@selector(observeExternalProcess)]) [memory observeExternalProcess]; else [memory interrupt];
            now = [episode[@"returned_capture"][@"uptime"] doubleValue];
            [memory observeNodes:returned.nodes activity:activity readable:YES];
            NSUInteger cooled = 0;
            for(PGElementNode *node in [PGElementNode flattenedNodes:returned.nodes]) if([memory shouldAvoidNode:node]) cooled++;
            Check(cooled == 1, @"actual delayed external origin must cool once on the actual recorded return tree");
            NSArray *returns = [[memory drainEvents] filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"stage == %@", @"protected_return"]];
            Check(returns.count == 1 && [returns.firstObject[@"execution_id"] isEqual:request[@"execution_id"]], @"counterfactual replay must retain its original execution identity");
        });
    scenario(@"external_exit_route_edge_blocked_on_first_background_exit", ^{
        PGModel *model = [PGModel new]; model.skipRestart = YES;
        __block NSTimeInterval now = 100.0;
        model.planningClock = ^{ return now; };
        NSMutableArray<NSDictionary *> *events = [NSMutableArray array];
        model.planningEventHandler = ^(NSDictionary *fields) { [events addObject:fields]; };
        PGElementNode *(^makeBtn)(NSString *, NSInteger) = ^(NSString *ident, NSInteger x) {
            PGElementNode *n = [PGElementNode new]; n.type = @"Button"; n.identifier = ident; n.label = ident; n.value = @"";
            n.rect = (PGElementRect){x, 200, 100, 44}; n.visible = YES; n.clickable = YES; n.interactive = YES;
            n.path = ident; n.children = @[];
            return n;
        };
        NSArray *loginNodes = @[makeBtn(@"oauth.wechat", 20), makeBtn(@"login.other", 150)];
        NSArray *deepNodes = @[makeBtn(@"deep.a", 20), makeBtn(@"deep.b", 150)];
        // Step 1: Observe Login, click oauth.wechat -> confirm navigation to DeepPage (learns route edge).
        [model observePlanningNodes:loginNodes activity:@"Login"];
        model.selector.target = @"oauth.wechat";
        PGOperate *first = [model operateForNodes:loginNodes activity:@"Login"];
        model.selector.target = nil;
        NSString *oauthActionID = first.actionID;
        Check(oauthActionID.length > 0, @"expected oauth.wechat action");
        [model notePlanningExecution:first succeeded:YES attempted:YES executionID:@"exec-1"];
        now += 0.5;
        [model observePlanningNodes:deepNodes activity:@"DeepPage"];
        [model observePlanningNodes:deepNodes activity:@"DeepPage"];
        // Register DeepPage's unexplored actions in PGGraph without executing them.
        (void)[model operateForNodes:deepNodes activity:@"DeepPage"];
        [model interruptPlanning];
        // Step 2: Exhaust login.other on Login so Login has no local frontier, forcing mode=route through oauth.wechat -> DeepPage.
        [model observePlanningNodes:loginNodes activity:@"Login"];
        model.selector.target = @"login.other";
        PGOperate *other = [model operateForNodes:loginNodes activity:@"Login"];
        model.selector.target = nil;
        [model notePlanningExecution:other succeeded:YES attempted:YES executionID:@"exec-2"];
        now += 0.5;
        [model observePlanningNodes:loginNodes activity:@"Login"];
        [model observePlanningNodes:loginNodes activity:@"Login"];
        // Step 3: Next choice on Login must route via oauth.wechat -> DeepPage.
        PGOperate *routed = [model operateForNodes:loginNodes activity:@"Login"];
        Check([routed.actionID isEqualToString:oauthActionID], @"expected route through oauth.wechat before external exit");
        [model notePlanningExecution:routed succeeded:YES attempted:YES executionID:@"exec-3"];
        // Step 4: App launches WeChat and leaves foreground before confirming navigation.
        now += 0.5;
        [model interruptPlanningForExternalExit];
        BOOL sawBlocked = NO;
        for(NSDictionary *ev in events)
        {
            if([ev[@"stage"] isEqual:@"external_exit_blocked"] && [ev[@"action_id"] isEqual:oauthActionID] && [ev[@"was_route"] boolValue])
                sawBlocked = YES;
        }
        Check(sawBlocked, @"route edge causing external foreground exit must emit external_exit_blocked");
        // Step 5: Returning to Login must NOT re-select oauth.wechat as a route.
        now += 0.5;
        [model observePlanningNodes:loginNodes activity:@"Login"];
        PGOperate *afterReturn = [model operateForNodes:loginNodes activity:@"Login"];
        Check(![afterReturn.actionID isEqualToString:oauthActionID], @"external-exit-blocked route action must not be re-selected on return");
    });
    scenario(@"external_exit_ordinary_action_blocked_after_two_exits_and_generic_interrupt_safe", ^{
        PGElementNode *(^makeBtn)(NSString *, NSInteger) = ^(NSString *ident, NSInteger x) {
            PGElementNode *n = [PGElementNode new]; n.type = @"Button"; n.identifier = ident; n.label = ident; n.value = @"";
            n.rect = (PGElementRect){x, 200, 100, 44}; n.visible = YES; n.clickable = YES; n.interactive = YES;
            n.path = ident; n.children = @[];
            return n;
        };
        NSArray *pageNodes = @[makeBtn(@"ext.link", 20), makeBtn(@"safe.btn", 150)];
        // Part A: Generic interruptPlanning must NOT emit external_exit_* or block the action.
        {
            PGModel *genericModel = [PGModel new]; genericModel.skipRestart = YES;
            NSMutableArray<NSDictionary *> *genericEvents = [NSMutableArray array];
            genericModel.planningEventHandler = ^(NSDictionary *fields) { [genericEvents addObject:fields]; };
            [genericModel observePlanningNodes:pageNodes activity:@"Hub"];
            genericModel.selector.target = @"ext.link";
            PGOperate *op0 = [genericModel operateForNodes:pageNodes activity:@"Hub"];
            genericModel.selector.target = nil;
            [genericModel notePlanningExecution:op0 succeeded:YES attempted:YES executionID:@"ext-0"];
            [genericModel interruptPlanning];
            for(NSDictionary *ev in genericEvents)
            {
                Check(![ev[@"stage"] isEqual:@"external_exit_observed"] && ![ev[@"stage"] isEqual:@"external_exit_blocked"],
                      @"generic interruptPlanning must not record external-exit penalties");
            }
        }
        // Part B: Ordinary action causing 1st external exit is observed; 2nd exit (via secondary probe) blocks it.
        PGModel *model = [PGModel new]; model.skipRestart = YES;
        model.selector.primaryFrontierActions = YES;
        __block NSTimeInterval now = 200.0;
        model.planningClock = ^{ return now; };
        NSMutableArray<NSDictionary *> *events = [NSMutableArray array];
        model.planningEventHandler = ^(NSDictionary *fields) { [events addObject:fields]; };
        // 1st external exit on ext.link (frontier choice, foregroundOwned=NO immediate background).
        [model observePlanningNodes:pageNodes activity:@"Hub"];
        model.selector.target = @"ext.link";
        PGOperate *op1 = [model operateForNodes:pageNodes activity:@"Hub"];
        model.selector.target = nil;
        NSString *extActionID = op1.actionID;
        Check(extActionID.length > 0, @"expected ext.link action");
        [model notePlanningExecution:op1 succeeded:YES attempted:YES executionID:@"ext-1" foregroundOwned:NO];
        now += 0.2;
        [model interruptPlanningForExternalExit];
        BOOL sawObserved = NO, sawBlocked = NO;
        for(NSDictionary *ev in events)
        {
            if([ev[@"stage"] isEqual:@"external_exit_observed"] && [ev[@"action_id"] isEqual:extActionID]) sawObserved = YES;
            if([ev[@"stage"] isEqual:@"external_exit_blocked"] && [ev[@"action_id"] isEqual:extActionID]) sawBlocked = YES;
        }
        Check(sawObserved && !sawBlocked, @"1st ordinary external exit should observe without immediate block");
        // Exhaust safe.btn so Hub reaches secondary probe mode where ext.link is still eligible after only 1 exit.
        now += 1.0;
        [model observePlanningNodes:pageNodes activity:@"Hub"];
        PGOperate *safeOp = [model operateForNodes:pageNodes activity:@"Hub"];
        Check(![safeOp.actionID isEqualToString:extActionID], @"expected safe.btn next");
        [model notePlanningExecution:safeOp succeeded:YES attempted:YES executionID:@"safe-1"];
        now += 0.5;
        [model observePlanningNodes:pageNodes activity:@"Hub"];
        [model observePlanningNodes:pageNodes activity:@"Hub"];
        // 2nd execution on ext.link (secondary probe) triggers 2nd external exit -> blocked!
        model.selector.target = @"ext.link";
        PGOperate *op2 = [model operateForNodes:pageNodes activity:@"Hub"];
        model.selector.target = nil;
        Check([op2.actionID isEqualToString:extActionID], @"expected ext.link to still be selectable for secondary probe after 1st exit");
        [model notePlanningExecution:op2 succeeded:YES attempted:YES executionID:@"ext-2"];
        now += 0.4;
        [model interruptPlanningForExternalExit];
        sawBlocked = NO;
        for(NSDictionary *ev in events)
        {
            if([ev[@"stage"] isEqual:@"external_exit_blocked"] && [ev[@"action_id"] isEqual:extActionID]) sawBlocked = YES;
        }
        Check(sawBlocked, @"2nd ordinary external exit must block action");
        now += 1.0;
        [model observePlanningNodes:pageNodes activity:@"Hub"];
        PGOperate *nextOp = [model operateForNodes:pageNodes activity:@"Hub"];
        Check(![nextOp.actionID isEqualToString:extActionID], @"blocked external-exit action must be excluded from selection");
    });
    scenario(@"content_advance_handles_arbitrary_length_wizard_and_stops_on_cycle", ^{
        PGModel *model = [PGModel new]; model.skipRestart = YES;
        __block NSTimeInterval now = 300.0;
        model.planningClock = ^{ return now; };
        NSArray *(^makeWizardPage)(NSString *) = ^(NSString *title) {
            PGElementNode *heading = [PGElementNode new]; heading.type = @"StaticText"; heading.identifier = @""; heading.label = title; heading.value = @"";
            heading.rect = (PGElementRect){40, 500, 300, 32}; heading.visible = YES; heading.clickable = NO; heading.interactive = NO;
            heading.path = @"heading"; heading.children = @[];
            PGElementNode *cta = [PGElementNode new]; cta.type = @"Button"; cta.identifier = @""; cta.label = @"Continue"; cta.value = @"";
            cta.rect = (PGElementRect){40, 740, 310, 48}; cta.visible = YES; cta.clickable = YES; cta.interactive = YES;
            cta.path = @"ocr-button/0"; cta.children = @[];
            return @[heading, cta];
        };
        // Part A: 12-step wizard (well beyond any hardcoded small cap) advances cleanly through all 12 unseen steps.
        NSArray *firstPage = makeWizardPage(@"Wizard Step 1");
        [model observePlanningNodes:firstPage activity:@"Wizard"];
        PGOperate *op = [model operateForNodes:firstPage activity:@"Wizard"];
        NSString *continueID = op.actionID;
        Check(continueID.length > 0 && [op.act isEqual:@"CLICK"], @"step 1 chooses Continue");
        for(NSUInteger step = 2; step <= 12; step++)
        {
            [model notePlanningExecution:op succeeded:YES attempted:YES executionID:[NSString stringWithFormat:@"wiz-%lu", (unsigned long)step]];
            now += 0.5;
            NSArray *nextPage = makeWizardPage([NSString stringWithFormat:@"Wizard Step %lu", (unsigned long)step]);
            [model observePlanningNodes:nextPage activity:@"Wizard"];
            [model observePlanningNodes:nextPage activity:@"Wizard"];
            op = [model operateForNodes:nextPage activity:@"Wizard"];
            Check([op.actionID isEqualToString:continueID] && [op.act isEqual:@"CLICK"],
                  [NSString stringWithFormat:@"step %lu must keep advancing on unseen contentKey", (unsigned long)step]);
        }
        // Part B: Cyclic wrap back to already-seen "Wizard Step 1" stops immediately (no infinite carousel loop).
        [model notePlanningExecution:op succeeded:YES attempted:YES executionID:@"wiz-wrap"];
        now += 0.5;
        [model observePlanningNodes:firstPage activity:@"Wizard"];
        [model observePlanningNodes:firstPage activity:@"Wizard"];
        PGOperate *afterWrap = [model operateForNodes:firstPage activity:@"Wizard"];
        Check(![afterWrap.actionID isEqualToString:continueID], @"repeating an already-seen contentKey must stop content_advance immediately");
    });
    return results;
}
