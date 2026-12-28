#import "recovery_probe_scenarios.h"
#import "PGRecoveryProbe.h"
#import "PGRecoveryLedger.h"
#import "PGEventLog.h"
#import "PGImageGate.h"
#import "PGOutsideGate.h"
#import "PGAppWatch.h"
#import "PGOperatePlayer.h"
#import "PGModel.h"
#import "PGBlockRecovery.h"
#import "PGObservationTrace.h"

@interface PGModel (RecoveryBuilderWhitebox)
- (PGOperate *)escapeOperate:(PGCycleEscape)escape nodes:(NSArray<PGElementNode *> *)nodes activity:(NSString *)activity;
@end

static void Check(BOOL ok, NSString *reason)
{
    if(!ok) @throw [NSException exceptionWithName:@"RecoveryProbeScenario" reason:reason userInfo:nil];
}
static PGElementNode *Node(NSString *type, NSString *identifier, NSString *label, PGElementRect rect)
{
    PGElementNode *node = [PGElementNode new]; node.type = type; node.identifier = identifier; node.label = label;
    node.value = @""; node.rect = rect; node.visible = YES; node.clickable = YES; node.interactive = YES; node.children = @[];
    return node;
}
static PGStepScreen *Screen(NSArray *nodes)
{
    PGStepScreen *screen = [PGStepScreen new]; screen.nodes = nodes; screen.activity = @"Generic.Page";
    screen.source = @"snapshot"; screen.usePoints = YES; screen.hierarchyInspected = YES;
    screen.screenSize = CGSizeMake(390, 844); screen.pixelSize = screen.screenSize; screen.fingerprint = 42;
    return screen;
}
static void Observe(PGRecoveryProbe *probe, PGStepScreen *screen, PGOverlayDecision *decision)
{
    screen.observationID = NSUUID.UUID.UUIDString; screen.captureStartedAt = NSProcessInfo.processInfo.systemUptime;
    [probe observeScreen:screen decision:decision foreground:YES];
}
static NSDictionary *Summary(PGEventLog *log) { return [log.anomalies fields][@"anomalies"]; }
static PGEventLog *Log(void)
{
    return [[PGEventLog alloc] initWithDirectory:[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString]];
}
static void Remove(PGEventLog *log)
{
    [log finish]; [[NSFileManager defaultManager] removeItemAtPath:log.filePath.stringByDeletingLastPathComponent error:NULL];
}
NSArray<NSDictionary *> *PGRecoveryProbeScenarios(void)
{
    NSMutableArray *results = [NSMutableArray array];
    void (^scenario)(NSString *, void (^)(void)) = ^(NSString *name, void (^body)(void)) {
        PGResetTestTransport();
        @try { body(); [results addObject:@{@"name": name, @"passed": @YES}]; }
        @catch(NSException *exception) { [results addObject:@{@"name": name, @"passed": @NO, @"reason": exception.reason ?: @""}]; }
    };
    scenario(@"recovery_event_log_persists_precise_consumption_clock", ^{
        PGEventLog *log = Log();
        [log recordEventType:@"hang_detected" fields:@{@"reason": @"clock_fixture", @"uptime": @(-1)}];
        [log recordEventType:@"recovery_finish" fields:nil]; [log finish];
        NSString *text = [NSString stringWithContentsOfFile:log.filePath encoding:NSUTF8StringEncoding error:NULL];
        NSTimeInterval previous = -1;
        for(NSString *line in [text componentsSeparatedByString:@"\n"])
        {
            if(!line.length) continue;
            NSDictionary *event = [NSJSONSerialization JSONObjectWithData:[line dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL];
            Check([event[@"uptime"] isKindOfClass:NSNumber.class] && [event[@"uptime"] doubleValue] > 0 &&
                [event[@"uptime"] doubleValue] >= previous, @"the actual ledger consumption clock must survive serialization and cannot be supplied by caller fields");
            previous = [event[@"uptime"] doubleValue];
        }
        Remove(log);
    });
    for(NSString *mode in @[@"nodes", @"outside", @"failure"])
    {
        scenario([@"execution_query_snapshot_is_recorded_" stringByAppendingString:mode], ^{
            PGEventLog *log = Log(); [log enableObservationTrace];
            PGTestSnapshotNodes = @[Node(@"Button", @"play", @"Play", (PGElementRect){40, 100, 120, 60})];
            PGTestSnapshotOutside = [mode isEqual:@"outside"];
            if([mode isEqual:@"failure"]) PGTestSnapshotFailure = @"simulated snapshot failure";
            XCUIApplication *app = [XCUIApplication new]; app.state = XCUIApplicationStateRunningForeground;
            PGOperate *operate = [PGOperate operateFromDictionary:@{@"act": @"CLICK_ID", @"id": @"play"}];
            [PGOperatePlayer traceOperate:operate nodes:@[] inApp:app cases:nil log:log timeoutMillis:8000 resolveElement:NO screen:CGSizeMake(390, 844) policy:[[PGExecutionPolicy alloc] initWithAllowsRestart:YES]];
            [log.observationTrace finishAt:NSProcessInfo.processInfo.systemUptime];
            NSString *text = [NSString stringWithContentsOfFile:log.observationTrace.filePath encoding:NSUTF8StringEncoding error:NULL];
            NSDictionary *request = nil, *read = nil, *result = nil;
            for(NSString *line in [text componentsSeparatedByString:@"\n"])
            {
                if(!line.length) continue;
                NSDictionary *row = [NSJSONSerialization JSONObjectWithData:[line dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL];
                if([row[@"kind"] isEqual:@"execution_input"]) request = row[@"payload"];
                if([row[@"kind"] isEqual:@"execution_snapshot"]) read = row[@"payload"];
                if([row[@"kind"] isEqual:@"execution_result"]) result = row[@"payload"];
            }
            Check(read && [read[@"execution_id"] isEqual:request[@"execution_id"]] && [read[@"execution_id"] isEqual:result[@"execution_id"]], @"the actual execution-stage query snapshot must be paired with its request and result");
            PGStepSnapshot *snapshot = [PGObservationTrace snapshotFromFields:read[@"snapshot"] error:NULL];
            Check(snapshot != nil && snapshot.outside == PGTestSnapshotOutside, @"outside ownership evidence was lost");
            if([mode isEqual:@"failure"]) Check(snapshot.failure.length > 0 && PGTestTapCount == 0, @"failed reads must retain failure without injecting");
            else Check(snapshot.nodes.count == 1 && [snapshot.nodes[0].identifier isEqual:@"play"], @"query-time nodes were replaced by old action input");
            if(PGTestSnapshotOutside) Check(PGTestTapCount == 0, @"recording must preserve outside injection rejection");
            Remove(log);
        });
    }
    for(NSNumber *choice in @[@(PGCycleEscapeBack), @(PGCycleEscapeCorner), @(PGCycleEscapeDismiss)])
    {
        scenario([NSString stringWithFormat:@"recovery_model_escape_%@_uses_real_builder_player_and_later_observations", choice], ^{
            PGEventLog *log = Log(); PGRecoveryProbe *probe = [[PGRecoveryProbe alloc] initWithLog:log];
            PGModel *model = [[PGModel alloc] initWithAgent:PGAgentKindUnspecified];
            model.selector.space = CGSizeMake(390, 844);
            PGStepScreen *origin = Screen(@[Node(@"Button", @"navigation.back", @"Back", (PGElementRect){5, 60, 44, 44})]);
            PGOverlayDecision *ordinary = [PGOverlayDecision new]; Observe(probe, origin, ordinary);
            PGOperate *escape = [model escapeOperate:choice.integerValue nodes:origin.nodes activity:origin.activity];
            NSString *expectedAct = choice.integerValue == PGCycleEscapeBack ? @"BACK" :
                (choice.integerValue == PGCycleEscapeCorner ? @"CLICK" : @"SWIPE");
            Check([escape.act isEqual:expectedAct], @"exercise actual BACK, corner click and dismiss builders");
            Check(!log.recovery.active, @"a recovery plan alone must not start an episode");
            XCUIApplication *app = [XCUIApplication new]; app.state = XCUIApplicationStateRunningForeground;
            PGExecutionPolicy *policy = [[PGExecutionPolicy alloc] initWithAllowsRestart:YES];
            PGOperateResult result = [PGOperatePlayer traceOperate:escape nodes:origin.nodes inApp:app cases:nil log:log timeoutMillis:8000 resolveElement:NO screen:origin.screenSize policy:policy];
            Check(result == PGOperateResultSuccess && log.recovery.awaitingObservation,
                @"production model BACK/corner/dismiss attempts must enter verification, not disappear from recovery accounting");
            Check([Summary(log)[@"recovery_episodes_recovered"] integerValue] == 0, @"successful return is not confirmed recovery");
            PGStepScreen *next = Screen(@[Node(@"Button", @"home.entry", @"Open", (PGElementRect){40, 160, 100, 44})]);
            Observe(probe, next, ordinary); [NSThread sleepForTimeInterval:0.51]; Observe(probe, next, ordinary);
            Check(!log.recovery.active && [Summary(log)[@"recovery_episodes_recovered"] integerValue] == 1,
                @"only fresh later ordinary observations confirm the model recovery");
            Remove(log);
        });
    }
    scenario(@"recovery_ordinary_back_and_remote_metadata_do_not_create_model_episode", ^{
        PGEventLog *log = Log();
        PGOperate *back = [PGOperate operateFromDictionary:@{@"act": @"BACK", @"recovery_source": @"model_cycle"}];
        XCUIApplication *app = [XCUIApplication new]; app.state = XCUIApplicationStateRunningForeground;
        PGExecutionPolicy *policy = [[PGExecutionPolicy alloc] initWithAllowsRestart:YES];
        PGOperateResult result = [PGOperatePlayer traceOperate:back nodes:@[] inApp:app cases:nil log:log timeoutMillis:8000 resolveElement:NO screen:CGSizeMake(390, 844) policy:policy];
        Check(result == PGOperateResultSuccess && !log.recovery.active && [Summary(log)[@"recovery_episodes_started"] integerValue] == 0,
            @"ordinary navigation or command JSON cannot impersonate model recovery");
        Remove(log);
    });
    scenario(@"recovery_model_metadata_cannot_authorize_protected_execution", ^{
        PGEventLog *log = Log();
        PGModel *model = [[PGModel alloc] initWithAgent:PGAgentKindUnspecified];
        PGOperate *back = [model escapeOperate:PGCycleEscapeBack nodes:@[] activity:@"Generic.Page"];
        XCUIApplication *app = [XCUIApplication new]; app.state = XCUIApplicationStateRunningForeground;
        PGExecutionPolicy *policy = [[PGExecutionPolicy alloc] initWithAllowsRestart:YES]; [policy holdForScene:@"overlay"];
        PGOperateResult result = [PGOperatePlayer traceOperate:back nodes:@[] inApp:app cases:nil log:log timeoutMillis:8000 resolveElement:NO screen:CGSizeMake(390, 844) policy:policy];
        Check(result == PGOperateResultSkipped && !log.recovery.active &&
            [Summary(log)[@"recovery_episodes_interrupted"] integerValue] == 1 &&
            [Summary(log)[@"recovery_episodes_recovered"] integerValue] == 0 && PGTestTapCount == 0,
            @"provenance is diagnostic only: gate denial closes the attempt without gesture or recovery credit");
        Remove(log);
    });
    scenario(@"recovery_gallery_gate_player_probe_needs_two_fresh_ordinary_reads", ^{
        PGEventLog *log = Log(); PGRecoveryProbe *probe = [[PGRecoveryProbe alloc] initWithLog:log];
        PGImageGate *gate = [PGImageGate new];
        XCUIApplication *app = [XCUIApplication new]; app.state = XCUIApplicationStateRunningForeground;
        PGStepScreen *preview = Screen(@[Node(@"Image", @"", @"", (PGElementRect){0, 286, 390, 300}),
            Node(@"Button", @"preview.close", @"Close", (PGElementRect){5, 40, 44, 44}),
            Node(@"StaticText", @"", @"3 / 20", (PGElementRect){170, 780, 70, 30})]);
        PGOverlayDecision *close = [gate decisionForScreen:preview application:app];
        Check(close.action == PGOverlayActionOperate && close.operate.act.length, @"production gallery gate must select its dedicated close");
        Observe(probe, preview, close);
        PGExecutionPolicy *policy = [[PGExecutionPolicy alloc] initWithAllowsRestart:YES]; [policy observeDecision:close scene:@"image"];
        PGOperateResult result = [PGOperatePlayer traceOperate:close.operate nodes:preview.nodes inApp:app cases:nil log:log timeoutMillis:8000 resolveElement:NO screen:preview.screenSize policy:policy];
        Check(result == PGOperateResultSuccess && log.recovery.awaitingObservation, @"successful injection only starts verification");
        Check([Summary(log)[@"recovery_episodes_recovered"] integerValue] == 0, @"command return cannot prove an exit");
        PGStepScreen *home = Screen(@[Node(@"Button", @"home.entry", @"Open", (PGElementRect){40, 160, 100, 44})]);
        PGOverlayDecision *first = [gate decisionForScreen:home application:app]; Observe(probe, home, first);
        Check(first.action != PGOverlayActionNone && [probe shouldWaitForVerification], @"first business frame retains the production gate hold");
        PGOverlayDecision *second = [gate decisionForScreen:home application:app]; Observe(probe, home, second);
        Check(second.action == PGOverlayActionNone && log.recovery.active, @"one ordinary frame is insufficient");
        [NSThread sleepForTimeInterval:0.51];
        PGOverlayDecision *third = [gate decisionForScreen:home application:app]; Observe(probe, home, third);
        Check(!log.recovery.active && [Summary(log)[@"recovery_episodes_recovered"] integerValue] == 1, @"two independently fresh ordinary observations confirm bounded exit evidence");
        NSLog(@"whitebox_recovery_episode %@", [log.anomalies line]);
        NSString *archive = NSProcessInfo.processInfo.environment[@"PEREGRINE_WHITEBOX_REPORT_DIR"];
        if(archive.length)
        {
            NSString *folder = [archive stringByAppendingPathComponent:@"recovery-probe"];
            [[NSFileManager defaultManager] createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:NULL];
            [log finish]; [[NSFileManager defaultManager] copyItemAtPath:log.filePath toPath:[folder stringByAppendingPathComponent:@"gallery-events.jsonl"] error:NULL];
        }
        Remove(log);
    });
    scenario(@"recovery_form_gate_player_probe_confirms_only_after_gate_release", ^{
        PGEventLog *log = Log(); PGRecoveryProbe *probe = [[PGRecoveryProbe alloc] initWithLog:log];
        PGOverlayGate *gate = [PGOverlayGate new]; gate.eventLog = log;
        PGElementNode *field = Node(@"TextField", @"answer", @"", (PGElementRect){40, 150, 250, 40}); field.value = @"filled";
        NSMutableArray *nodes = [NSMutableArray arrayWithObject:field];
        for(NSUInteger i = 0; i < 4; i++) [nodes addObject:Node(@"Cell", [NSString stringWithFormat:@"key.%lu", (unsigned long)i],
            @[@"A", @"B", @"C", @"D"][i], (PGElementRect){20 + (NSInteger)i * 80, 350, 60, 45})];
        PGStepScreen *form = Screen(nodes);
        XCUIApplication *app = [XCUIApplication new]; app.state = XCUIApplicationStateRunningForeground;
        PGOverlayDecision *exit = [gate decisionForScreen:form application:app];
        Check(exit.action == PGOverlayActionOperate && exit.operate.act.length > 0, @"filled word-bank form must use a dedicated exit");
        Observe(probe, form, exit);
        PGExecutionPolicy *policy = [[PGExecutionPolicy alloc] initWithAllowsRestart:YES]; [policy observeDecision:exit scene:@"overlay"];
        PGOperateResult result = [PGOperatePlayer traceOperate:exit.operate nodes:form.nodes inApp:app cases:nil log:log timeoutMillis:8000 resolveElement:NO screen:form.screenSize policy:policy];
        [gate noteDecision:exit succeeded:result == PGOperateResultSuccess];
        Check(result == PGOperateResultSuccess && [Summary(log)[@"recovery_episodes_recovered"] integerValue] == 0,
            @"form exit command return is insufficient");
        PGStepScreen *home = Screen(@[Node(@"Button", @"home.entry", @"Open", (PGElementRect){40, 160, 100, 44})]);
        NSUInteger ordinary = 0;
        for(NSUInteger i = 0; i < 6 && log.recovery.active; i++)
        {
            [gate beginStep];
            PGOverlayDecision *decision = [gate decisionForScreen:home application:app];
            Observe(probe, home, decision);
            if(decision.action == PGOverlayActionNone)
            {
                ordinary += 1;
                if(ordinary == 1) [NSThread sleepForTimeInterval:0.51];
            }
        }
        Check(ordinary >= 2 && !log.recovery.active && [Summary(log)[@"recovery_episodes_recovered"] integerValue] == 1,
            @"production form release and later fresh observations must both precede confirmation");
        Remove(log);
    });
    // Device witness: the share close returned, followed by twelve fresh
    // ordinary captures, but the origin remained protected_unknown. Exercise
    // the actual detector -> Probe -> Player -> Ledger chain with generic UI.
    for(NSString *source in @[@"snapshot", @"stub"])
    {
        for(NSString *method in @[@"close", @"dismiss"])
        {
            scenario([NSString stringWithFormat:@"recovery_share_%@_%@_confirms_only_fresh_ordinary_exit", source, method], ^{
                PGEventLog *log = Log(); PGRecoveryProbe *probe = [[PGRecoveryProbe alloc] initWithLog:log];
                PGOutsideGate *gate = [PGOutsideGate new];
                PGStepScreen *share = Screen(@[Node(@"Button", @"share.item", @"Copy", (PGElementRect){40, 500, 100, 44})]);
                share.source = source; share.activity = @"UIActivityContentView";
                if([method isEqual:@"close"])
                    share.nodes = [share.nodes arrayByAddingObject:Node(@"Button", @"sheet.close", @"Close", (PGElementRect){330, 440, 40, 40})];
                PGOverlayDecision *exit = [gate decisionForScreen:share];
                Check(exit.action == PGOverlayActionOperate && [exit.outcomeScene isEqual:@"share"],
                    @"a recognized share exit must carry its detector evidence without claiming the application is outside");
                Check(!share.outside && [exit.operate.act isEqual:[method isEqual:@"close"] ? @"CLICK" : @"SWIPE"],
                    @"classification must preserve the existing dedicated close/dismiss operation and ownership");
                Observe(probe, share, exit);
                PGExecutionPolicy *policy = [[PGExecutionPolicy alloc] initWithAllowsRestart:YES]; [policy observeDecision:exit scene:@"outside"];
                XCUIApplication *app = [XCUIApplication new]; app.state = XCUIApplicationStateRunningForeground;
                PGOperateResult result = [PGOperatePlayer traceOperate:exit.operate nodes:share.nodes inApp:app cases:nil log:log timeoutMillis:8000 resolveElement:NO screen:share.screenSize policy:policy];
                Check(result == PGOperateResultSuccess && log.recovery.awaitingObservation &&
                    [log.recovery.currentEpisode[@"origin_scene"] isEqual:@"share"] &&
                    [Summary(log)[@"recovery_episodes_recovered"] integerValue] == 0,
                    @"share command return must enter verification without recovery credit");
                // A still-present share remains protected, even if its identity changes.
                share.nodes = [share.nodes arrayByAddingObject:Node(@"Button", @"share.other", @"Other", (PGElementRect){160, 500, 100, 44})];
                Observe(probe, share, [gate decisionForScreen:share]);
                Check(log.recovery.active && [Summary(log)[@"recovery_episodes_recovered"] integerValue] == 0,
                    @"changed share content must not prove dismissal");
                PGStepScreen *home = Screen(@[Node(@"Button", @"home.entry", @"Open", (PGElementRect){40, 160, 100, 44})]); home.source = source;
                PGOverlayDecision *ordinary = [gate decisionForScreen:home];
                Observe(probe, home, ordinary);
                Check([probe shouldWaitForVerification], @"one ordinary observation must not release recovery verification");
                [NSThread sleepForTimeInterval:0.51];
                [probe observeScreen:home decision:ordinary foreground:YES];
                Check(log.recovery.active, @"reusing an observation must not count as independent confirmation");
                Observe(probe, home, ordinary); [NSThread sleepForTimeInterval:0.51]; Observe(probe, home, ordinary);
                Check(!log.recovery.active && [Summary(log)[@"recovery_episodes_recovered"] integerValue] == 1 &&
                    [Summary(log)[@"recovery_episodes_unknown"] integerValue] == 0,
                    @"two independently fresh ordinary observations must confirm share dismissal without exhausting twelve samples");
                Remove(log);
            });
        }
        scenario([@"recovery_share_persistent_" stringByAppendingString:source], ^{
            PGEventLog *log = Log(); PGRecoveryProbe *probe = [[PGRecoveryProbe alloc] initWithLog:log];
            PGOutsideGate *gate = [PGOutsideGate new];
            PGStepScreen *share = Screen(@[Node(@"Button", @"shareCell.copy", @"Copy", (PGElementRect){40, 500, 100, 44})]); share.source = source;
            PGOverlayDecision *exit = [gate decisionForScreen:share]; Observe(probe, share, exit);
            PGExecutionPolicy *policy = [[PGExecutionPolicy alloc] initWithAllowsRestart:NO]; [policy observeDecision:exit scene:@"outside"];
            XCUIApplication *app = [XCUIApplication new]; app.state = XCUIApplicationStateRunningForeground;
            [PGOperatePlayer traceOperate:exit.operate nodes:share.nodes inApp:app cases:nil log:log timeoutMillis:8000 resolveElement:NO screen:share.screenSize policy:policy];
            for(NSUInteger i = 0; i < 12; i++) Observe(probe, share, [gate decisionForScreen:share]);
            Check(!log.recovery.active && [Summary(log)[@"recovery_episodes_not_recovered"] integerValue] == 1 &&
                [Summary(log)[@"recovery_episodes_recovered"] integerValue] == 0 && PGTestTerminateCount == 0,
                @"persistent recognized sharing UI must end as not_recovered within the existing sample budget without restarting");
            Remove(log);
        });
    }
    scenario(@"recovery_unclassified_protected_exit_stays_unknown", ^{
        PGEventLog *log = Log(); PGRecoveryProbe *probe = [[PGRecoveryProbe alloc] initWithLog:log];
        PGStepScreen *unknown = Screen(@[Node(@"Button", @"custom.close", @"Close", (PGElementRect){330, 100, 40, 40})]);
        PGOutsideGate *gate = [PGOutsideGate new];
        Check([gate decisionForScreen:unknown].action == PGOverlayActionNone,
            @"a business close control without sharing evidence must not become a share scene");
        PGOverlayDecision *exit = [PGOverlayDecision new]; exit.action = PGOverlayActionOperate; exit.operate = [PGOperate clickOnNode:unknown.nodes.firstObject];
        Observe(probe, unknown, exit);
        PGExecutionPolicy *policy = [[PGExecutionPolicy alloc] initWithAllowsRestart:YES]; [policy observeDecision:exit scene:@"outside"];
        XCUIApplication *app = [XCUIApplication new]; app.state = XCUIApplicationStateRunningForeground;
        [PGOperatePlayer traceOperate:exit.operate nodes:unknown.nodes inApp:app cases:nil log:log timeoutMillis:8000 resolveElement:NO screen:unknown.screenSize policy:policy];
        PGStepScreen *home = Screen(@[Node(@"Button", @"home.entry", @"Open", (PGElementRect){40, 160, 100, 44})]);
        for(NSUInteger i = 0; i < 12; i++) Observe(probe, home, [gate decisionForScreen:home]);
        Check([Summary(log)[@"recovery_episodes_unknown"] integerValue] == 1 && [Summary(log)[@"recovery_episodes_recovered"] integerValue] == 0,
            @"outside execution metadata alone must not manufacture sharing or outside ownership evidence");
        Remove(log);
    });
    scenario(@"recovery_platform_photo_page_stays_outside_with_restart_disabled", ^{
        PGEventLog *log = Log(); PGRecoveryProbe *probe = [[PGRecoveryProbe alloc] initWithLog:log];
        PGStepScreen *picker = Screen(@[Node(@"Button", @"PickerOnboardingHeaderViewIcon", @"", (PGElementRect){150, 120, 90, 90})]);
        PGOverlayDecision *decision = [[PGOutsideGate new] decisionForScreen:picker];
        Check(decision.action == PGOverlayActionForeground && picker.outside, @"real platform identifier must stay in the outside gate");
        PGExecutionPolicy *policy = [[PGExecutionPolicy alloc] initWithAllowsRestart:NO];
        PGAppWatch *watch = [[PGAppWatch alloc] initWithPolicy:policy]; watch.eventLog = log;
        XCUIApplication *app = [XCUIApplication new]; app.state = XCUIApplicationStateRunningForeground;
        Observe(probe, picker, decision);
        for(NSUInteger i = 0; i < 4; i++) [watch returnFromForeignScreen:app allowsRestart:NO];
        for(NSUInteger i = 0; i < 12; i++) Observe(probe, picker, decision);
        Check(PGTestTerminateCount == 0 && PGTestLaunchCount == 0, @"no-restart must survive persistent system UI");
        Check([Summary(log)[@"recovery_episodes_recovered"] integerValue] == 0 && [Summary(log)[@"recovery_episodes_not_recovered"] integerValue] == 1,
            @"activation returning never converts persistent picker content into success");
        Remove(log);
    });
    scenario(@"recovery_probe_value_state_and_geometry_are_separate", ^{
        PGEventLog *log = Log(); PGRecoveryProbe *probe = [[PGRecoveryProbe alloc] initWithLog:log];
        PGElementNode *node = Node(@"Switch", @"settings.option", @"Option", (PGElementRect){40, 160, 100, 44}); node.value = @"0";
        PGStepScreen *screen = Screen(@[node]); PGOverlayDecision *ordinary = [PGOverlayDecision new];
        Observe(probe, screen, ordinary);
        [log recordEventType:@"hang_detected" fields:@{@"reason": @"same_signature"}];
        [log recordEventType:@"recovery_attempt" fields:@{@"source": @"whitebox", @"phase": @"attempt"}];
        [log recordEventType:@"recovery_attempt" fields:@{@"source": @"whitebox", @"phase": @"commands_returned"}];
        node.rect = (PGElementRect){50, 180, 100, 44}; Observe(probe, screen, ordinary);
        [NSThread sleepForTimeInterval:0.51]; Observe(probe, screen, ordinary);
        Check([Summary(log)[@"recovery_episodes_recovered"] integerValue] == 0, @"layout movement does not prove leaving the original state");
        node.value = @"1"; Observe(probe, screen, ordinary);
        [NSThread sleepForTimeInterval:0.51]; Observe(probe, screen, ordinary);
        Check([Summary(log)[@"recovery_episodes_recovered"] integerValue] == 1, @"confirmed value-state change is distinguishable from coordinates");
        Remove(log);
    });
    scenario(@"recovery_finalization_after_capture_exception_preserves_unknown_once", ^{
        PGEventLog *log = Log(); PGRecoveryProbe *probe = [[PGRecoveryProbe alloc] initWithLog:log];
        [log recordEventType:@"recovery_attempt" fields:@{@"source": @"outside", @"phase": @"attempt"}];
        [log recordEventType:@"recovery_attempt" fields:@{@"source": @"outside", @"phase": @"commands_returned"}];
        BOOL caught = NO;
        @try
        {
            @try { @throw [NSException exceptionWithName:@"CaptureTransportFailure" reason:@"fixture" userInfo:nil]; }
            @finally { [probe finish]; }
        }
        @catch(NSException *exception) { caught = [exception.name isEqual:@"CaptureTransportFailure"]; }
        [probe finish];
        Check(caught && !log.recovery.active && [Summary(log)[@"recovery_episodes_unknown"] integerValue] == 1 &&
            [Summary(log)[@"recovery_episodes_recovered"] integerValue] == 0, @"finally closes once without swallowing the capture failure");
        Remove(log);
    });
    scenario(@"recovery_cached_semantics_and_unknown_origin_never_confirm", ^{
        PGEventLog *log = Log(); PGRecoveryProbe *probe = [[PGRecoveryProbe alloc] initWithLog:log];
        PGStepScreen *screen = Screen(@[Node(@"Button", @"old", @"Old", (PGElementRect){10, 160, 100, 44})]);
        screen.hierarchyInspected = NO; screen.source = @"corrected";
        PGOverlayDecision *ordinary = [PGOverlayDecision new]; Observe(probe, screen, ordinary);
        [log recordEventType:@"hang_detected" fields:@{@"reason": @"same_signature"}];
        [log recordEventType:@"recovery_attempt" fields:@{@"source": @"whitebox", @"phase": @"attempt"}];
        [log recordEventType:@"recovery_attempt" fields:@{@"source": @"whitebox", @"phase": @"commands_returned"}];
        screen.nodes = @[Node(@"Button", @"new", @"New", (PGElementRect){10, 160, 100, 44})];
        screen.hierarchyInspected = YES; screen.source = @"snapshot";
        for(NSUInteger i = 0; i < 12; i++) Observe(probe, screen, ordinary);
        Check([Summary(log)[@"recovery_episodes_recovered"] integerValue] == 0 && [Summary(log)[@"recovery_episodes_unknown"] integerValue] == 1,
            @"cached or missing origin cannot support recovery attribution");
        Remove(log);
    });
    return results;
}
