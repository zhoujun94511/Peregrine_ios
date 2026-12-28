// Exercise production Player/Policy/Receipt/Ledger. Only window observations
// and XCTest drag transport are fixtures, including on the old production tree.
#include <math.h>
@interface PGBackWindowApp : XCUIApplication
@property NSInteger coordinateCalls;
@property NSInteger changeOnCoordinate;
@property NSInteger throwOnCoordinate;
@property BOOL failFrame;
@property CGRect changedFrame;
@end
@implementation PGBackWindowApp
- (CGRect)frame
{
    if(self.failFrame) @throw [NSException exceptionWithName:@"WindowUnavailable" reason:@"fixture window read failed" userInfo:nil];
    return [super frame];
}
- (XCUICoordinate *)coordinateWithNormalizedOffset:(CGVector)offset
{
    self.coordinateCalls++;
    if(self.throwOnCoordinate<0 || self.coordinateCalls==self.throwOnCoordinate)
        @throw [NSException exceptionWithName:@"CoordinateUnavailable" reason:@"fixture coordinate failed" userInfo:nil];
    XCUICoordinate *coordinate=[super coordinateWithNormalizedOffset:offset];
    if(self.coordinateCalls==self.changeOnCoordinate) self.frame=self.changedFrame;
    return coordinate;
}
@end
@interface PGBackWindowLog : PGPreparationLog
@property PGBackWindowApp *application;
@property NSString *changePhase;
@property BOOL loseForeground;
@end
@implementation PGBackWindowLog
- (void)recordEventType:(NSString *)type fields:(NSDictionary *)fields
{
    [super recordEventType:type fields:fields];
    if([type isEqual:@"action_phase"] && [fields[@"phase"] isEqual:self.changePhase])
    {
        if(self.loseForeground) self.application.state=XCUIApplicationStateRunningBackground;
        else self.application.frame=self.application.changedFrame;
    }
}
@end
static NSArray *PGBackGestureScenarios(void)
{
    NSMutableArray *rows=[NSMutableArray new];
    NSMutableArray *cases=[NSMutableArray new];
    NSArray *sizes=@[@[@320,@568],@[@393,@852],@[@430,@932],@[@852,@393],@[@1024,@768],@[@1440,@900]];
    for(NSString *act in @[@"BACK",@"FORCE_BACK"])
        for(NSArray *size in sizes) [cases addObject:@{@"mode":@"geometry",@"act":act,@"size":size}];
    for(NSString *mode in @[@"stale_portrait",@"offset_window",@"zero_width",@"nan_width",@"tiny_window",
        @"frame_failure",@"coordinate_failure",@"changes_in_coordinate",@"changes_in_diagnostic",
        @"background_diagnostic",@"missing_permit",@"protected_permit",@"gesture_exception",@"non_back_unchanged"])
        for(NSString *act in @[@"BACK",@"FORCE_BACK"]) [cases addObject:@{@"mode":mode,@"act":act}];
    for(NSDictionary *test in cases)
    {
        PGResetTestTransport();
        NSString *mode=test[@"mode"],*act=test[@"act"];
        NSArray *size=test[@"size"] ?: @[@393,@852];
        CGRect frame=CGRectMake(0,0,[size[0] doubleValue],[size[1] doubleValue]);
        NSString *dir=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        PGBackWindowLog *log=[[PGBackWindowLog alloc] initWithDirectory:dir];
        PGBackWindowApp *app=[PGBackWindowApp new];app.frame=frame;app.state=XCUIApplicationStateRunningForeground;
        app.changedFrame=CGRectMake(0,0,852,393);log.application=app;
        PGOperate *operate=[PGOperate new];operate.act=act;
        CGSize observed=frame.size;
        PGExecutionPolicy *policy=[[PGExecutionPolicy alloc] initWithAllowsRestart:NO];
        NSMutableDictionary *row=[@{@"name":[NSString stringWithFormat:@"back_gesture_%@_%@_%@",mode,act,size[0]]} mutableCopy];
        @try
        {
            if([mode isEqual:@"stale_portrait"]) {app.frame=app.changedFrame;frame=app.changedFrame;}
            if([mode isEqual:@"offset_window"]) {frame.origin=CGPointMake(180,70);app.frame=frame;}
            if([mode isEqual:@"zero_width"]) app.frame=CGRectMake(0,0,0,852);
            if([mode isEqual:@"nan_width"]) app.frame=CGRectMake(0,0,NAN,852);
            if([mode isEqual:@"tiny_window"]) app.frame=CGRectMake(0,0,2,2);
            if([mode isEqual:@"frame_failure"]) app.failFrame=YES;
            if([mode isEqual:@"coordinate_failure"]) app.throwOnCoordinate=1;
            if([mode isEqual:@"changes_in_coordinate"]) app.changeOnCoordinate=1;
            if([mode isEqual:@"changes_in_diagnostic"]) log.changePhase=@"inject_gesture";
            if([mode isEqual:@"background_diagnostic"]) {log.changePhase=@"inject_gesture";log.loseForeground=YES;}
            if([mode isEqual:@"missing_permit"]) [policy holdForScene:@"paywall"];
            if([mode isEqual:@"protected_permit"])
            {PGOverlayDecision *d=[PGOverlayDecision new];d.action=PGOverlayActionOperate;d.operate=operate;d.outcomeScene=@"paywall";
             [policy observeDecision:d scene:@"paywall"];}
            if([mode isEqual:@"gesture_exception"]) PGTestInjectionFailures=1;
            if([mode isEqual:@"non_back_unchanged"]) {operate.act=@"SWIPE_UP";operate.rect=(PGElementRect){20,120,200,300};}
            PGExecutionReceipt *receipt=nil;
            PGOperateResult result=[PGOperatePlayer traceOperate:operate nodes:@[] inApp:app cases:nil log:log timeoutMillis:8000
                resolveElement:NO screen:observed policy:policy receipt:&receipt];
            BOOL rejects=[@[@"zero_width",@"nan_width",@"tiny_window",@"frame_failure",@"coordinate_failure",
                @"changes_in_coordinate",@"changes_in_diagnostic",@"background_diagnostic",@"missing_permit"] containsObject:mode];
            row[@"injected"]=@(receipt.injectionAttempted);row[@"result"]=@(result);row[@"drags"]=PGTestDrags;
            if(rejects)
                Check(PGTestTapCount==0 && !receipt.injectionAttempted && result!=PGOperateResultSuccess,
                    @"Invalid, changed, background or unpermitted windows must not receive an input");
            else if([mode isEqual:@"gesture_exception"])
                Check(result==PGOperateResultExecutionFailed && receipt.injectionAttempted && PGTestTapCount==1,
                    @"A throwing drag remains one attempted failed input, without a hidden retry");
            else
            {
                Check(result==PGOperateResultSuccess && receipt.injectionAttempted && PGTestDrags.count==1,
                    @"One admitted request must create exactly one drag and one attempted-input receipt");
                NSDictionary *drag=PGTestDrags.firstObject;
                if([mode isEqual:@"non_back_unchanged"])
                    Check(![drag[@"explicit_velocity"] boolValue],@"Ordinary exploration swipes keep their existing transport");
                else
                {
                    NSArray *start=drag[@"start"],*end=drag[@"end"];
                    double sx=[start[0] doubleValue]-frame.origin.x,sy=[start[1] doubleValue]-frame.origin.y;
                    double ex=[end[0] doubleValue]-frame.origin.x,ey=[end[1] doubleValue]-frame.origin.y;
                    double travel=(ex-sx)/frame.size.width;
                    Check(sx>=0 && sx<=3 && ex<frame.size.width && fabs(sy-frame.size.height*.5)<1 && fabs(sy-ey)<1,
                        @"The actual drag must stay inside the current logical window, from its edge at mid height");
                    Check(travel>.5 && travel<.95 && (![act isEqual:@"FORCE_BACK"] || travel>.75),
                        @"Back must cross a useful portion of every width; ForceBack must remain longer");
                    Check([drag[@"explicit_velocity"] boolValue] && [drag[@"velocity"] doubleValue]>0,
                        @"Back must request an explicit XCTest velocity");
                    Check([log.rows filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"event_type == %@",@"back_gesture"]].count>0,
                        @"The actual geometry and transport choice must be measurable in production events");
                    Check([[log.anomalies fields][@"anomalies"][@"recovery_episodes_recovered"] integerValue]==0,
                        @"A returned drag alone must not claim that the page was exited");
                }
            }
            row[@"passed"]=@YES;
        }
        @catch(NSException *exception) {row[@"passed"]=@NO;row[@"reason"]=exception.reason ?: exception.name;}
        [log finish];[rows addObject:row];[[NSFileManager defaultManager] removeItemAtPath:dir error:NULL];
    }
    return rows;
}

static NSArray *PGBackRejectedPlanningScenarios(void)
{
    NSMutableArray *rows=[NSMutableArray new];
    for(NSString *mode in @[@"invalid_window",@"coordinate_unavailable",@"restart_cooldown",
        @"restart_cooldown_1",@"restart_cooldown_2",@"restart_cooldown_3",@"duplicate_receipt",
        @"missing_receipt",@"source_boundary",@"fresh_frontier"])
    {
        PGResetTestTransport();
        NSString *dir=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        PGPreparationLog *log=[[PGPreparationLog alloc] initWithDirectory:dir];
        __block NSTimeInterval now=NSProcessInfo.processInfo.systemUptime;log.clock=^NSTimeInterval{return now;};
        PGModel *model=[PGModel new];model.skipRestart=YES;
        BOOL cooldown=[mode hasPrefix:@"restart_cooldown"], recoveringTransport=[mode hasPrefix:@"restart_cooldown_"];
        NSUInteger cooldownAttempts=recoveringTransport ? [[mode componentsSeparatedByString:@"_"] lastObject].integerValue : 8;
        if(cooldown) model.skipRestart=NO;
        [model setValue:[PGCandidateDeterministicSelector new] forKey:@"selector"];
        PGExplorationFeedback *feedback=[[PGExplorationFeedback alloc] initWithModel:model log:log clock:^NSTimeInterval{return now;}];
        PGBackWindowApp *app=[PGBackWindowApp new];app.state=XCUIApplicationStateRunningForeground;app.throwOnCoordinate=-1;
        if([mode isEqual:@"invalid_window"]) app.frame=CGRectMake(0,0,0,852);
        PGElementNode *caption=CoreNode(@"generic.heading",@"Section",20);
        caption.type=@"StaticText";caption.clickable=NO;caption.interactive=NO;
        PGStepScreen *screen=CoreScreen(@"Generic.NoFrontier",@[CoreNode(@"generic.seed",@"Open section",20),caption]);
        NSMutableArray *escapes=[NSMutableArray new];
        NSMutableDictionary *row=[@{@"name":[@"back_gesture_rejected_planning_" stringByAppendingString:mode]} mutableCopy];
        @try
        {
            // Establish a real semantic planner and consume its one frontier
            // through the real Player before testing refused fallback Back.
            Observe(feedback,screen);PGOperate *seed=Choice(model,screen);
            Check([seed.act isEqual:@"CLICK"],@"The seed must be a real reachable frontier");
            CoreExecute(feedback,seed,screen,log);
            PGRecoveryProbe *probe=[[PGRecoveryProbe alloc] initWithLog:log];
            CycleObserve(feedback,probe,screen,&now);
            Check(model.planningState!=nil,@"Rejected Back regression must exercise the semantic planner");
            if(cooldown) [model setValue:@(cooldownAttempts) forKey:@"explorationRestartCooldown"];
            NSUInteger initialInputs=PGTestTapCount,initialEvents=log.rows.count;
            BOOL bounded=cooldown || [@[@"invalid_window",@"coordinate_unavailable"] containsObject:mode];
            NSUInteger limit=bounded ? 80 : ([mode isEqual:@"missing_receipt"] ? 20 : 2);
            for(NSUInteger i=0;i<limit;i++)
            {
                now+=.2;
                if(i==1 && [mode isEqual:@"source_boundary"]) screen.source=@"stub";
                Observe(feedback,screen);PGOperate *operate=Choice(model,screen);
                if(model.explorationExhausted) {row[@"exhausted_at"]=@(i);break;}
                BOOL escape=[operate.recoverySource isEqual:@"exploration_cycle"];
                if(escape) [escapes addObject:operate.act];
                else Check([operate.act isEqual:@"BACK"],@"No-frontier fixture must choose the real fallback Back");
                if(recoveringTransport && escape) app.throwOnCoordinate=0;
                Check([feedback prepareOperate:operate screen:screen]==PGTargetReadinessReady,@"Nonpoint fallback requires no target binding");
                PGExecutionReceipt *receipt=nil;
                PGOperateResult result=[PGOperatePlayer traceOperate:operate nodes:screen.nodes inApp:app cases:nil log:log timeoutMillis:8000
                    resolveElement:NO screen:screen.screenSize policy:[[PGExecutionPolicy alloc] initWithAllowsRestart:NO] receipt:&receipt];
                if(recoveringTransport && escape)
                    Check(receipt.injectionAttempted && result==PGOperateResultSuccess,@"Recovered transport must really consume the remaining cooldown through gestures");
                else Check(!receipt.injectionAttempted && result!=PGOperateResultSuccess,@"Unavailable window/coordinate remains zero real input");
                [feedback noteExecution:operate result:result screen:screen receipt:[mode isEqual:@"missing_receipt"] ? nil : receipt];
                if([mode isEqual:@"duplicate_receipt"])
                    for(NSUInteger j=0;j<10;j++) [feedback noteExecution:operate result:result screen:screen receipt:receipt];
                [feedback finishStep];
                if(!bounded) Check(escapes.count==0 && !model.explorationExhausted,@"Missing, duplicate or source-separated receipts cannot exhaust a fresh budget");
            }
            if(bounded)
            {
                Check(model.explorationExhausted && [row[@"exhausted_at"] integerValue]<20,
                    @"Repeated refused fallback Back must terminate a bounded escape ladder, not reselect through 80 frames");
                Check([escapes isEqual:@[@"SWIPE_UP",@"SWIPE_DOWN",@"BACK"]],@"Refusals use the original finite directional ladder exactly once");
                CycleRunnerEnd(model,log,!model.skipRestart);
            }
            if([mode isEqual:@"fresh_frontier"])
            {
                screen=CoreScreen(@"Generic.NewFrontier",@[CoreNode(@"generic.open",@"Open section",20)]);
                Observe(feedback,screen);PGOperate *next=Choice(model,screen);
                Check([next.act isEqual:@"CLICK"] && !model.explorationExhausted,@"A genuinely available frontier outranks rejected-Back recovery");
            }
            if(recoveringTransport)
                Check(PGTestTapCount==initialInputs+3 && PGTestTerminateCount==0 && PGTestLaunchCount==0,
                    @"A ladder admitted during cooldown must remain non-lifecycle even if its real gestures spend the remaining cooldown");
            Check(PGTestTapCount==initialInputs+(recoveringTransport ? 3 : 0) && model.graph.transitions.count==0 && model.pendingPlanningExecutionID.length==0,
                @"Rejected preparations cannot become attempted input, graph navigation or pending execution");
            for(NSDictionary *event in [log.rows subarrayWithRange:NSMakeRange(initialEvents,log.rows.count-initialEvents)])
                if([event[@"event_type"] isEqual:@"exploration_planning"] && (!recoveringTransport || [event[@"phase"] isEqual:@"back_preparation_refused"]))
                    Check(![event[@"attempt_recorded"] boolValue] && ![event[@"attempted"] boolValue],@"Request budget must not inflate actual attempts");
            row[@"escapes"]=escapes;row[@"passed"]=@YES;
        }
        @catch(NSException *exception) {row[@"passed"]=@NO;row[@"reason"]=exception.reason ?: exception.name;}
        row[@"events"]=log.rows;[log finish];[rows addObject:row];[[NSFileManager defaultManager] removeItemAtPath:dir error:NULL];
    }
    return rows;
}
