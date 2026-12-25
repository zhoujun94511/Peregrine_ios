// Exact saved frames for the two real windows; named mutation cases below
// are synthetic. Gate, sealed policy, Player and feedback are production code.
@interface PGFreshPaywallLog : PGEventLog
@property NSTimeInterval clock;
@end
@implementation PGFreshPaywallLog
- (NSTimeInterval)currentUptime {return self.clock;}
@end
static PGStepScreen *PWFrame(NSDictionary *frame)
{
    NSError *error=nil;PGStepScreen *s=[PGObservationTrace screenFromFrame:frame error:&error];
    Require(s!=nil && error==nil,@"Exact saved public frame must decode through the production codec");return s;
}
static PGElementNode *PWExit(PGStepScreen *s,NSArray *rect)
{
    for(PGElementNode *n in [PGElementNode flattenedNodes:s.nodes])
        if(n.rect.left==[rect[0] integerValue] && n.rect.top==[rect[1] integerValue] &&
           n.rect.width==[rect[2] integerValue] && n.rect.height==[rect[3] integerValue]) return n;
    @throw [NSException exceptionWithName:@"PaywallFixture" reason:@"Saved exit target missing" userInfo:nil];
}
static void PWFresh(PGStepScreen *s,PGFreshPaywallLog *log)
{log.clock+=1;s.captureStartedAt=log.clock;s.observationID=NSUUID.UUID.UUIDString;s.fingerprint++;}
static PGOverlayDecision *PWDecide(PGOverlayGate *gate,PGExecutionPolicy *policy,XCUIApplication *app,PGStepScreen *s)
{
    [gate beginStep];[policy beginStep];PGOverlayDecision *d=[gate decisionForScreen:s application:app];
    [policy observeDecision:d scene:@"overlay"];
    if(d.action!=PGOverlayActionNone)
    {
        PGOperate *ordinary=[PGOperate clickOnNode:Node(@"Button",@"unrelated",@"Ordinary",(PGElementRect){20,400,80,44})];
        Require([[policy denialForOperate:ordinary nodes:s.nodes foreground:YES resolveElement:NO] isEqual:@"protected_scene"],
            @"A paywall or uncertain departure must never authorize generic exploration");
    }
    return d;
}
static void PWPlay(PGOverlayGate *gate,PGExecutionPolicy *policy,XCUIApplication *app,PGStepScreen *s,
                   PGOverlayDecision *d,PGFreshPaywallLog *log,BOOL fail)
{
    Require(d.action==PGOverlayActionOperate && d.operate.act.length>0,@"Only a real dedicated command may be played");
    PGTestInjectionFailures=fail?1:0;PGExecutionReceipt *receipt=nil;
    PGOperateResult result=[PGClockOperatePlayer traceOperate:d.operate nodes:s.nodes inApp:app cases:nil log:log timeoutMillis:8000
        resolveElement:NO screen:s.screenSize policy:policy receipt:&receipt];
    Require(fail ? (result==PGOperateResultExecutionFailed && receipt.injectionAttempted) :
        (result==PGOperateResultSuccess && receipt.injectionAttempted),@"Dedicated action must execute the actual sealed Player path");
    log.clock=MAX(log.clock,s.captureStartedAt)+.1;[gate noteDecision:d succeeded:result==PGOperateResultSuccess];
}
static NSArray *PGPaywallFreshExitScenarios(void)
{
    NSString *path=NSProcessInfo.processInfo.environment[@"PEREGRINE_PAYWALL_FRESH_FIXTURE"];
    NSDictionary *fixture=path?[NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:path] options:0 error:NULL]:nil;
    NSMutableArray *rows=[NSMutableArray new];
    NSMutableArray *cases=[NSMutableArray arrayWithArray:@[@"recorded_0",@"recorded_1",@"same_exit_finite",@"geometry_jitter",
        @"duplicate_observation",@"capture_before_return",@"missing_observation",@"unread_capture",@"unknown_boundary",
        @"ordinary_confirms_new_visit",@"disabled_exit",@"commerce_disguised_exit",@"unnamed_corner",@"no_feedback",
        @"failed_close",@"late_feedback",@"restart_disabled",@"new_exit_after_back",@"changing_exit_names_bounded",
        @"pixel_changes_bounded",@"duplicate_ordinary_cannot_reset",@"missing_ordinary_cannot_reset",
        @"missing_metadata_from_start"]];
    for(NSString *mode in cases)
    {
        PGResetTestTransport();PGHostStepSnapshotNodes=nil;
        NSString *dir=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        PGFreshPaywallLog *log=[[PGFreshPaywallLog alloc] initWithDirectory:dir];
        NSMutableDictionary *row=[@{@"name":[@"paywall_fresh_" stringByAppendingString:mode],
            @"input_kind":[mode hasPrefix:@"recorded_"]?@"exact recorded frames with fixture execution clock":@"explicit synthetic mutation of recorded frames"} mutableCopy];
        @try {
            Require([fixture[@"version"] isEqual:@1] && [fixture[@"windows"] count]==2,@"Two exact complete windows must be configured");
            NSDictionary *w=fixture[@"windows"][[mode isEqual:@"recorded_1"]?1:0];
            PGStepScreen *first=PWFrame(w[@"before_close"]),*next=PWFrame(w[@"after_close"]);
            if([mode isEqual:@"missing_metadata_from_start"]) {first.observationID=nil;first.captureStartedAt=0;}
            log.clock=first.captureStartedAt;
            PGOverlayGate *gate=[PGOverlayGate new];gate.eventLog=log;gate.allowsRestart=![mode isEqual:@"restart_disabled"];
            PGExecutionPolicy *policy=[[PGExecutionPolicy alloc] initWithAllowsRestart:gate.allowsRestart];
            XCUIApplication *app=[XCUIApplication new];app.state=XCUIApplicationStateRunningForeground;
            PGOverlayDecision *d=PWDecide(gate,policy,app,first),*old=d;
            Require([d.outcomeScene isEqual:@"paywall"] && [d.operate.act isEqual:@"CLICK"] &&
                d.operate.rect.left==[w[@"original_close_rect"][0] integerValue],@"Original complete paywall must choose its original safe exit");
            if(![mode isEqual:@"no_feedback"]) PWPlay(gate,policy,app,first,d,log,[mode isEqual:@"failed_close"]);

            if([mode hasPrefix:@"recorded_"] || [@[@"failed_close",@"late_feedback",@"new_exit_after_back"] containsObject:mode])
            {
                if([mode isEqual:@"new_exit_after_back"])
                {
                    PWFresh(first,log);d=PWDecide(gate,policy,app,first);
                    Require([d.operate.act isEqual:@"BACK"],@"Same exit must retain the normal Back step");PWPlay(gate,policy,app,first,d,log,NO);
                    PWFresh(next,log);
                }
                else log.clock=next.captureStartedAt;
                d=PWDecide(gate,policy,app,next);
                Require([d.outcomeScene isEqual:@"paywall"] && [d.operate.act isEqual:@"CLICK"] &&
                    d.operate.rect.left==[w[@"fresh_close_rect"][0] integerValue] && d.operate.rect.top==[w[@"fresh_close_rect"][1] integerValue],
                    @"A new independent safe exit must be attempted before escalating the old paywall ladder");
                if([mode isEqual:@"late_feedback"]) {[gate noteDecision:old succeeded:YES];[gate noteDecision:old succeeded:NO];}
                PWPlay(gate,policy,app,next,d,log,NO);
                PGStepScreen *ordinary=PWFrame(w[@"ordinary"]);log.clock=ordinary.captureStartedAt;
                PGOverlayDecision *hold=PWDecide(gate,policy,app,ordinary);
                Require(hold.action==PGOverlayActionOperate && hold.operate.act.length==0,@"First missing paywall keeps the original protection wait");
                PWFresh(ordinary,log);hold=PWDecide(gate,policy,app,ordinary);
                Require(hold.action==PGOverlayActionNone && PGTestLaunchCount==0,@"Two ordinary frames finish exit without extra Back or restart");
            }
            else if([@[@"duplicate_observation",@"capture_before_return",@"missing_observation",@"unread_capture",@"no_feedback"] containsObject:mode])
            {
                if([mode isEqual:@"duplicate_observation"]) {next.observationID=first.observationID;next.captureStartedAt=first.captureStartedAt;}
                if([mode isEqual:@"capture_before_return"]) next.captureStartedAt=log.clock-.01;
                if([mode isEqual:@"missing_observation"]) next.observationID=nil;
                if([mode isEqual:@"unread_capture"]) next.hierarchyInspected=NO;
                d=PWDecide(gate,policy,app,next);
                Require(![d.operate.act isEqual:@"CLICK"],@"Unproven freshness or missing returned-command correlation cannot earn a bonus exit");
                if([@[@"duplicate_observation",@"capture_before_return",@"unread_capture"] containsObject:mode])
                    Require(d.action==PGOverlayActionOperate && d.operate.act.length==0,@"Known stale/unread captures cannot advance the ladder");
            }
            else if([@[@"disabled_exit",@"commerce_disguised_exit",@"unnamed_corner"] containsObject:mode])
            {
                PGElementNode *exit=PWExit(next,w[@"fresh_close_rect"]);
                if([mode isEqual:@"disabled_exit"]) exit.enabled=@NO;
                if([mode isEqual:@"commerce_disguised_exit"]) {exit.label=@"Close and Subscribe";exit.identifier=@"";}
                if([mode isEqual:@"unnamed_corner"]) {exit.label=@"";exit.identifier=@"";}
                log.clock=next.captureStartedAt;d=PWDecide(gate,policy,app,next);
                Require(![d.operate.act isEqual:@"CLICK"],@"Newness cannot authorize disabled, commercial or unnamed content");
            }
            else if([mode isEqual:@"unknown_boundary"] || [mode isEqual:@"ordinary_confirms_new_visit"] ||
                [mode isEqual:@"duplicate_ordinary_cannot_reset"] || [mode isEqual:@"missing_ordinary_cannot_reset"] ||
                [mode isEqual:@"missing_metadata_from_start"])
            {
                PGStepScreen *ordinary=PWFrame(w[@"ordinary"]);log.clock=ordinary.captureStartedAt;
                if([mode isEqual:@"missing_metadata_from_start"]) {ordinary.observationID=nil;ordinary.captureStartedAt=0;}
                d=PWDecide(gate,policy,app,ordinary);Require(d.operate.act.length==0,@"Absence cannot reuse a pending exit");
                if([mode isEqual:@"ordinary_confirms_new_visit"])
                {PWFresh(ordinary,log);Require(PWDecide(gate,policy,app,ordinary).action==PGOverlayActionNone,@"Second ordinary frame ends the old visit");}
                if([mode isEqual:@"duplicate_ordinary_cannot_reset"] || [mode isEqual:@"missing_ordinary_cannot_reset"] ||
                    [mode isEqual:@"missing_metadata_from_start"])
                {
                    if([mode isEqual:@"missing_ordinary_cannot_reset"]) ordinary.observationID=nil;
                    Require(PWDecide(gate,policy,app,ordinary).action==PGOverlayActionOperate,
                        @"Duplicated or missing ordinary observation must not replenish the visit's budget");
                }
                PWFresh(next,log);d=PWDecide(gate,policy,app,next);
                Require([mode isEqual:@"ordinary_confirms_new_visit"] ? [d.operate.act isEqual:@"CLICK"] : ![d.operate.act isEqual:@"CLICK"],
                    @"An uncertain absence severs bonus correlation; only a confirmed new visit renews initial close permission");
            }
            else
            {
                NSMutableArray *acts=[NSMutableArray array];
                for(NSUInteger i=0;i<9;i++)
                {
                    PGStepScreen *s=[mode isEqual:@"changing_exit_names_bounded"]?next:first;
                    if([mode isEqual:@"changing_exit_names_bounded"])
                        PWExit(s,w[@"fresh_close_rect"]).identifier=[NSString stringWithFormat:@"generic.close.%lu",(unsigned long)i];
                    if([mode isEqual:@"geometry_jitter"])
                    {PGElementNode *n=PWExit(s,i==0?w[@"original_close_rect"]:@[@358,@104,@30,@30]);n.rect=(PGElementRect){358,104,30,30};}
                    PWFresh(s,log);d=PWDecide(gate,policy,app,s);[acts addObject:d.operate.act ?: @""];
                    if(d.operate.act.length) PWPlay(gate,policy,app,s,d,log,NO);
                }
                row[@"following_actions"]=acts;
                NSUInteger clicks=0,backs=0,restarts=0;for(NSString *a in acts)
                {if([a isEqual:@"CLICK"]) clicks++;if([a isEqual:@"BACK"]) backs++;if([a isEqual:@"RESTART"]) restarts++;}
                Require(clicks<=1 && backs<=2 && restarts<=1,@"Changing names or pixels cannot renew the continuous visit's finite request budgets");
                Require([acts.lastObject length]==0,@"The exhausted paywall remains protected without another command loop");
                if([mode isEqual:@"restart_disabled"]) Require(restarts==0 && PGTestLaunchCount==0,@"Disabled restart cannot be requested or launched");
                if([mode isEqual:@"geometry_jitter"]) Require(clicks==0,@"Moving the same named exit is not a new semantic exit");
            }
            row[@"passed"]=@YES;
        } @catch(NSException *e) {row[@"passed"]=@NO;row[@"reason"]=e.reason ?: e.name;}
        @finally {[log finish];[[NSFileManager defaultManager] removeItemAtPath:dir error:NULL];}
        [rows addObject:row];
    }
    return rows;
}
