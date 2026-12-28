// Temporary-driver-only scenarios. Production decisions, receipts and ledger;
// only observations, clock and public XCTest transport are host fixtures.
@interface PGDSApplication : XCUIApplication
@property BOOL failCoordinatePreparation;
@property NSUInteger coordinateQueries;
@end
@implementation PGDSApplication
- (XCUICoordinate *)coordinateWithNormalizedOffset:(CGVector)offset
{
    self.coordinateQueries++;
    if(self.failCoordinatePreparation)
        @throw [NSException exceptionWithName:@"DSCoordinateTransport" reason:@"coordinate preparation unavailable before injection" userInfo:nil];
    return [super coordinateWithNormalizedOffset:offset];
}
@end

static NSUInteger DSEvents(PGPreparationLog *log,NSString *type,NSString *field,NSString *value)
{
    NSUInteger count=0;
    for(NSDictionary *e in log.rows)
        if([e[@"event_type"] isEqual:type] && (!field || [e[field] isEqual:value])) count++;
    return count;
}
static PGStepScreen *DSScreen(BOOL visual,NSUInteger frame)
{
    if(visual) return VCVisual(frame,20);
    return CoreScreen(@"Generic.Delivery",@[CoreNode(@"ordinary.open",[NSString stringWithFormat:@"Open item %lu",(unsigned long)frame],20)]);
}
static PGOperate *DSChoice(PGModel *model,PGStepScreen *screen)
{return screen.usePoints ? Choice(model,screen) : VCChoice(model,screen);}
static PGExecutionReceipt *DSPlay(PGExplorationFeedback *f,PGModel *model,PGOperate *op,PGStepScreen *screen,
                                  PGDSApplication *app,PGPreparationLog *log,BOOL recovery,BOOL bindingFailure)
{
    PGTestSnapshotNodes=screen.nodes;PGTestElements=@[];
    if(!bindingFailure && screen.usePoints && [PGTargetReadiness supportsOperate:op])
    {
        XCUIElement *live=[XCUIElement new];live.exists=YES;live.enabled=YES;live.elementType=XCUIElementTypeButton;
        live.identifier=op.queryIdentifier ?: @"";live.label=op.queryText ?: @"";live.value=@"";
        live.frame=CGRectMake(op.rect.left,op.rect.top,op.rect.width,op.rect.height);PGTestElements=@[live];
    }
    PGExecutionReceipt *receipt=nil;
    PGOperateResult result=[PGOperatePlayer traceOperate:op nodes:screen.nodes inApp:app cases:nil log:log timeoutMillis:8000
        resolveElement:screen.usePoints screen:screen.screenSize policy:[[PGExecutionPolicy alloc] initWithAllowsRestart:NO] receipt:&receipt];
    Check(receipt.executionID.length>0 && receipt.finalState==XCUIApplicationStateRunningForeground,
        @"The real Player must finish and supply its own foreground receipt");
    if(recovery) RecoveryResult(f,op,result,receipt);
    else {CoreRunnerFailure(model,op,result,receipt,log);[f noteExecution:op result:result screen:screen receipt:receipt];}
    return receipt;
}
static NSArray *PGDeliveryStallScenarios(void)
{
    NSMutableArray *rows=[NSMutableArray new];
    NSArray *modes=@[@"pixel_coordinate_failure_80",@"semantic_binding_failure_80",@"churning_plan_80",
        @"churn_then_new_candidate_succeeds",@"pixel_failure_then_candidate_succeeds",@"passive_wait_queries",
        @"duplicate_zero_receipt",@"missing_receipt",@"stale_zero_receipt",@"expired_unconsumed_receipt",@"source_boundary",
        @"protected_boundary",@"foreground_boundary",@"recovery_verification_wait",@"pixel_recovery_verification_retains_budget",
        @"metrics_delivery_failure",@"metrics_scope_cancellation",@"metrics_legacy_reason_optional"];
    for(NSString *mode in modes)
    {
        PGResetTestTransport();__block NSTimeInterval now=NSProcessInfo.processInfo.systemUptime;
        NSString *dir=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        PGPreparationLog *log=[[PGPreparationLog alloc] initWithDirectory:dir];log.clock=^NSTimeInterval{return now;};
        PGModel *model=[PGModel new];model.skipRestart=YES;
        [model setValue:[PGCandidateDeterministicSelector new] forKey:@"selector"];
        PGExplorationFeedback *f=[[PGExplorationFeedback alloc] initWithModel:model log:log clock:^NSTimeInterval{return now;}];
        PGDSApplication *app=[PGDSApplication new];app.state=XCUIApplicationStateRunningForeground;
        PGBlockRecovery *guard=[PGBlockRecovery new];PGRecoveryProbe *probe=[[PGRecoveryProbe alloc] initWithLog:log];
        NSMutableDictionary *row=[@{@"name":[@"delivery_stall_" stringByAppendingString:mode]} mutableCopy];
        NSMutableArray *trace=[NSMutableArray new],*recoveries=[NSMutableArray new];
        @try
        {
            BOOL longRun=[mode hasSuffix:@"_80"],visual=[mode hasPrefix:@"pixel_"];
            PGStepScreen *s=DSScreen(visual,0);
            if(longRun)
            {
                BOOL churn=[mode isEqual:@"churning_plan_80"];
                app.failCoordinatePreparation=YES; // Also deny recovery transport: no scripted escape success.
                for(NSUInteger i=0;i<80;i++)
                {
                    now+=.2;if(churn) s=DSScreen(NO,i);
                    s.fingerprint=i+1;s.observationID=NSUUID.UUID.UUIDString;s.captureStartedAt=now;
                    [probe observeScreen:s decision:nil foreground:YES];Observe(f,s);
                    PGOperate *recovery=[f recoveryForSignature:[NSString stringWithFormat:@"animated:%lu",(unsigned long)i] guard:guard allowsRestart:NO];
                    PGOperate *op=recovery ?: f.pendingOperate ?: DSChoice(model,s);
                    if(recovery)
                    {
                        [recoveries addObject:@{@"frame":@(i),@"act":op.act ?: @"",@"source":op.recoverySource ?: @""}];
                        [log recordEventType:@"hang_detected" fields:@{@"reason":@"cycle_recovery",@"recovery":op.act ?: @""}];
                        RecoveryBoundary(f,op);
                    }
                    else op=[f guardVisualOperate:op screen:s signature:@"animated"];
                    PGTargetReadinessStatus status=recovery ? PGTargetReadinessReady : [f prepareOperate:op screen:s];
                    NSMutableDictionary *step=[@{@"frame":@(i),@"act":op.act ?: @"",@"readiness":@(status),@"recovery":@(recovery!=nil)} mutableCopy];
                    if(status==PGTargetReadinessReady && op.act.length && ![op.act isEqual:@"WAIT"])
                    {
                        PGExecutionReceipt *receipt=DSPlay(f,model,op,s,app,log,recovery!=nil,!visual);
                        step[@"receipt"]=receipt.executionID;step[@"injection_attempted"]=@(receipt.injectionAttempted);
                        Check(!receipt.injectionAttempted,@"Unavailable transport/binding must remain a real zero-injection result");
                    }
                    [trace addObject:step];[f finishStep];
                }
                row[@"frames"]=@80;row[@"recovery_requests"]=recoveries;
                Check(PGTestTapCount==0 && model.graph.transitions.count==0 && model.pendingPlanningExecutionID.length==0,
                    @"Zero delivery cannot become an executed edge, pending execution or effective attempt");
                if(visual) Check(model.graph.states.count==0 && VCEvents(log,@"attempt")==0,
                    @"Pixel failures cannot become semantic coverage or visual input attempts");
                else for(NSDictionary *e in log.rows)
                    if([e[@"event_type"] isEqual:@"exploration_planning"])
                        Check(![e[@"attempt_recorded"] boolValue] && ![e[@"attempted"] boolValue],
                            @"Invalidated or unbound plans cannot consume frontier attempts");
                Check(recoveries.count>0 && recoveries.count<=3,
                    [NSString stringWithFormat:@"80 zero-input frames require a finite escape (1..3 requests), observed %lu",(unsigned long)recoveries.count]);
                NSSet *directions=[NSSet setWithArray:[recoveries valueForKey:@"act"]];
                Check(directions.count==recoveries.count,@"Persistent zero injection cannot rearm the same recovery direction indefinitely");
                Check(DSEvents(log,@"preparation_budget",@"stage",@"exhausted")>0 || model.explorationExhausted,
                    @"Continuous undelivered planning must expose preparation/planner exhaustion");
                Check([log.recovery.lastFinishedEpisode[@"result"] isEqual:@"recovered"]==NO,
                    @"Failed recovery transport never proves a recovered destination");
            }
            else if([mode isEqual:@"churn_then_new_candidate_succeeds"] || [mode isEqual:@"pixel_failure_then_candidate_succeeds"])
            {
                for(NSUInteger i=0;i<3;i++)
                {
                    s=DSScreen(visual,i);Observe(f,s);PGOperate *op=DSChoice(model,s);
                    PGTargetReadinessStatus status=[f prepareOperate:op screen:s];
                    if(visual) {app.failCoordinatePreparation=YES;DSPlay(f,model,op,s,app,log,NO,NO);}
                    else Check(status==PGTargetReadinessWait,@"A new changing candidate retains its first safety observation");
                    [f finishStep];now+=.1;
                }
                now+=5; // The continuous failure clock is due; a new candidate still gets one chance.
                s=CoreScreen(@"Generic.Fresh",@[CoreNode(@"fresh",@"Open fresh section",220)]);Observe(f,s);
                Check([f recoveryForSignature:@"fresh" guard:guard allowsRestart:NO]==nil,@"New preparable candidate must retain one opportunity");
                PGOperate *op=Choice(model,s);Check([f prepareOperate:op screen:s]==PGTargetReadinessWait,@"New candidate needs original safety wait");
                [f finishStep];now+=.1;Observe(f,s);
                Check([f recoveryForSignature:@"fresh" guard:guard allowsRestart:NO]==nil && [f prepareOperate:op screen:s]==PGTargetReadinessReady,
                    @"Preparation exhaustion cannot preempt a matching second observation");
                app.failCoordinatePreparation=NO;PGExecutionReceipt *receipt=DSPlay(f,model,op,s,app,log,NO,NO);
                Check(receipt.injectionAttempted && PGTestTapCount==1,@"One genuinely ready fresh candidate must reach Player once");
            }
            else if([mode isEqual:@"passive_wait_queries"])
            {
                s=DSScreen(NO,0);
                for(NSUInteger i=0;i<80;i++)
                {
                    Observe(f,s);PGOperate *wait=[PGOperate new];wait.act=@"WAIT";
                    [f prepareOperate:wait screen:s];
                    for(NSUInteger q=0;q<4;q++)
                        Check([f recoveryForSignature:@"same" guard:guard allowsRestart:NO]==nil,@"Read-only repeated queries cannot advance a failure budget");
                    [f finishStep];now+=.2;
                }
                Check(DSEvents(log,@"preparation_budget",@"stage",@"cancelled")==0 && PGTestTapCount==0,
                    @"Passive waiting must not be labelled preparation failure or input");
            }
            else if([@[@"duplicate_zero_receipt",@"missing_receipt",@"stale_zero_receipt",@"expired_unconsumed_receipt"] containsObject:mode])
            {
                s=DSScreen(NO,0);Observe(f,s);PGOperate *op=Choice(model,s);
                [f prepareOperate:op screen:s];[f finishStep];now+=.1;Observe(f,s);
                Check([f prepareOperate:op screen:s]==PGTargetReadinessReady,@"Receipt test starts with real completed preparation");
                BOOL expired=[mode isEqual:@"expired_unconsumed_receipt"];
                PGExecutionReceipt *receipt=nil;
                if(expired)
                {
                    // A genuine receipt never previously delivered to Feedback.
                    // It arrives only after its prepared intent has expired.
                    PGTestElements=@[];PGTestSnapshotNodes=s.nodes;
                    PGOperateResult result=[PGOperatePlayer traceOperate:op nodes:s.nodes inApp:app cases:nil log:log timeoutMillis:8000
                        resolveElement:YES screen:s.screenSize policy:[[PGExecutionPolicy alloc] initWithAllowsRestart:NO] receipt:&receipt];
                    Check(result==PGOperateResultTargetNotFound,@"Delayed receipt comes from actual binding failure");
                    [f finishStep];now+=60;s=DSScreen(NO,1);Observe(f,s);
                    PGOperate *next=Choice(model,s);[f prepareOperate:next screen:s];
                }
                else receipt=DSPlay(f,model,op,s,app,log,NO,YES);
                Check(!receipt.injectionAttempted && PGTestQueryCount>0,@"Receipt must originate in a real failed binding query");
                NSUInteger failures=DSEvents(log,@"preparation_budget",@"stage",@"cancelled");
                if([mode isEqual:@"stale_zero_receipt"])
                {
                    [f finishStep];now+=.1;s=DSScreen(NO,1);Observe(f,s);op=Choice(model,s);[f prepareOperate:op screen:s];
                }
                for(NSUInteger i=0;i<20;i++) [f noteExecution:op result:PGOperateResultTargetNotFound screen:s
                    receipt:[mode isEqual:@"missing_receipt"] ? nil : receipt];
                Check(DSEvents(log,@"preparation_budget",@"stage",@"cancelled")==failures,
                    @"Missing, duplicate or foreign stale receipt cannot manufacture additional preparation failures");
                Check(PGTestTapCount==0 && model.graph.transitions.count==0,@"Replayed receipts grant no input or graph edge");
            }
            else if([mode isEqual:@"pixel_recovery_verification_retains_budget"])
            {
                s=DSScreen(YES,0);PGOperate *escape=nil;app.failCoordinatePreparation=YES;
                for(NSUInteger i=0;i<20 && !escape;i++)
                {
                    now+=.2;s.observationID=NSUUID.UUID.UUIDString;s.captureStartedAt=now;
                    [probe observeScreen:s decision:nil foreground:YES];Observe(f,s);
                    escape=[f recoveryForSignature:@"pixel" guard:guard allowsRestart:NO];
                    if(escape) break;
                    PGOperate *op=DSChoice(model,s);[f prepareOperate:op screen:s];DSPlay(f,model,op,s,app,log,NO,NO);[f finishStep];
                }
                Check([escape.recoverySource isEqual:@"preparation_budget"],@"Pixel zero-delivery must first enter real preparation recovery");
                [log recordEventType:@"hang_detected" fields:@{@"reason":@"cycle_recovery",@"recovery":escape.act}];
                RecoveryBoundary(f,escape);app.failCoordinatePreparation=NO;
                PGExecutionReceipt *receipt=DSPlay(f,model,escape,s,app,log,YES,NO);[f finishStep];
                Check(receipt.injectionAttempted && [probe shouldWaitForVerification],@"Actual returned recovery needs a separate destination observation");
                NSUInteger actions=DSEvents(log,@"action_start",nil,nil);
                NSUInteger waits=0,observations=0;
                while(log.recovery.awaitingObservation && observations<20)
                {
                    s=VCVisual(observations+20,20);now+=.3;s.observationID=NSUUID.UUID.UUIDString;s.captureStartedAt=now;
                    [f beginStep];[probe observeScreen:s decision:nil foreground:YES];observations++;
                    if([probe shouldWaitForVerification])
                    {
                        [f holdForRecoveryVerificationWithScreen:s];[f finishStep];waits++;
                        Check(f.pendingOperate==nil,@"While Probe waits, Runner must retain no executable plan");
                        Check(actions==DSEvents(log,@"action_start",nil,nil),@"Probe waiting cannot select or execute another action");
                        continue;
                    }
                    // This is exactly the Runner's branch after Probe releases.
                    [f observeScreen:s];[f finishStep];
                }
                row[@"verification_wait_frames"]=@(waits);row[@"verification_observations"]=@(observations);
                row[@"verification_result"]=log.recovery.lastFinishedEpisode[@"result"] ?: @"";
                row[@"awaiting_before_exploration"]=@(log.recovery.awaitingObservation);
                Check(waits>0 && !log.recovery.active && ![probe shouldWaitForVerification],
                    @"Probe must finish bounded pixel verification before ordinary exploration resumes");
                Check(actions==DSEvents(log,@"action_start",nil,nil),@"Pixel verification cannot re-enter Player");
                app.failCoordinatePreparation=YES;
                for(NSUInteger i=0;i<60;i++)
                {
                    now+=.2;s=VCVisual(i+30,20);Observe(f,s);
                    PGOperate *recovery=[f recoveryForSignature:@"pixel-after-verification" guard:guard allowsRestart:NO];
                    Check(![recovery.recoverySource isEqual:@"preparation_budget"],@"Unknown pixel verification cannot rearm the exhausted preparation BACK");
                    if(recovery) {RecoveryBoundary(f,recovery);[recoveries addObject:recovery.act];DSPlay(f,model,recovery,s,app,log,YES,NO);}
                    else
                    {
                        PGOperate *op=DSChoice(model,s);
                        if([f prepareOperate:op screen:s]==PGTargetReadinessReady) DSPlay(f,model,op,s,app,log,NO,NO);
                    }
                    [f finishStep];
                }
                Check(recoveries.count<=2 && DSEvents(log,@"preparation_budget",@"stage",@"exhausted")==1,
                    @"Post-verification failure keeps one finite episode instead of endless preparation BACKs");
                Check(model.graph.states.count==0 && model.graph.transitions.count==0 &&
                    ![log.recovery.lastFinishedEpisode[@"result"] isEqual:@"recovered"],@"Pixel verification never proves page progress or coverage");
            }
            else if([mode hasPrefix:@"metrics_"])
            {
                if([mode isEqual:@"metrics_delivery_failure"])
                {
                    s=DSScreen(YES,0);Observe(f,s);PGOperate *op=DSChoice(model,s);
                    Check([f prepareOperate:op screen:s]==PGTargetReadinessReady,@"Metric chain starts with real pixel preparation");
                    app.failCoordinatePreparation=YES;PGExecutionReceipt *receipt=DSPlay(f,model,op,s,app,log,NO,NO);
                    Check(!receipt.injectionAttempted && app.coordinateQueries==1 && DSEvents(log,@"action_end",@"result",@"execution_failed")==1,
                        @"Delivery metric must start from actual Player coordinate transport failure");
                }
                else if([mode isEqual:@"metrics_scope_cancellation"])
                {
                    s=DSScreen(NO,0);Observe(f,s);PGOperate *op=DSChoice(model,s);
                    Check([f prepareOperate:op screen:s]==PGTargetReadinessWait,@"Scope metric starts with a genuine pending plan");
                    [f finishStep];now+=.1;s=DSScreen(NO,1);Observe(f,s);
                }
                else
                {
                    // The existing readiness rejection emits the old cancelled
                    // event shape, without either new reason. Do not add zeroes.
                    s=Screen(NO);Observe(f,s);model.selector.target=@"Alpha";PGOperate *op=Choice(model,s);model.selector.target=nil;
                    Check([f prepareOperate:op screen:s]==PGTargetReadinessCancelled,@"Legacy metric control uses actual covered-target rejection");
                }
                [f finishStep];
                NSDictionary *metrics=[log.anomalies fields][@"anomalies"];
                NSUInteger delivery=0,scope=0;
                for(NSDictionary *e in log.rows)
                    if([e[@"event_type"] isEqual:@"preparation_budget"] && [e[@"stage"] isEqual:@"cancelled"])
                    {
                        delivery += [e[@"reason"] isEqual:@"execution_not_injected"];
                        scope += [e[@"reason"] isEqual:@"candidate_scope_changed"];
                    }
                row[@"delivery_failure_events"]=@(delivery);row[@"scope_cancellation_events"]=@(scope);
                Check(delivery ? (metrics[@"preparation_delivery_failures"]!=nil && [metrics[@"preparation_delivery_failures"] unsignedIntegerValue]==delivery) :
                    metrics[@"preparation_delivery_failures"]==nil,@"Optional delivery metric must equal actual cancellation events, absent when none exist");
                Check(scope ? (metrics[@"preparation_scope_cancellations"]!=nil && [metrics[@"preparation_scope_cancellations"] unsignedIntegerValue]==scope) :
                    metrics[@"preparation_scope_cancellations"]==nil,@"Optional scope metric must equal actual cancellation events, absent when none exist");
                Check(PGTestTapCount==0,@"Metric aggregation grants no input authority");
                if([mode isEqual:@"metrics_delivery_failure"]) Check(delivery==1,@"Player failure must reach Feedback, EventLog and Trail once");
                if([mode isEqual:@"metrics_scope_cancellation"]) Check(scope==1,@"Observed scope invalidation must reach EventLog and Trail once");
                if([mode isEqual:@"metrics_legacy_reason_optional"]) Check(delivery==0 && scope==0 &&
                    DSEvents(log,@"preparation_budget",@"stage",@"cancelled")==1,@"Old cancellation logs stay meaningful without fabricated new zero fields");
            }
            else if([mode isEqual:@"recovery_verification_wait"])
            {
                s=DSScreen(NO,0);s.observationID=NSUUID.UUID.UUIDString;s.captureStartedAt=now;
                [probe observeScreen:s decision:nil foreground:YES];Observe(f,s);
                PGOperate *back=[PGOperate new];back.act=@"BACK";back.recoverySource=@"preparation_budget";
                [log recordEventType:@"hang_detected" fields:@{@"reason":@"cycle_recovery",@"recovery":@"BACK"}];RecoveryBoundary(f,back);
                PGExecutionReceipt *receipt=DSPlay(f,model,back,s,app,log,YES,NO);
                Check(receipt.injectionAttempted && [probe shouldWaitForVerification],@"Returned BACK requires independent verification");
                NSUInteger actions=DSEvents(log,@"action_start",nil,nil);
                for(NSUInteger i=0;i<3;i++)
                {
                    [f beginStep];[f holdForRecoveryVerificationWithScreen:s];[f finishStep];
                    Check(f.pendingOperate==nil && [probe shouldWaitForVerification],@"Verification wait retains no executable plan");
                }
                Check(actions==DSEvents(log,@"action_start",nil,nil) && ![log.recovery.lastFinishedEpisode[@"result"] isEqual:@"recovered"],
                    @"Repeated verification waits cannot inject or invent recovery success");
            }
            else
            {
                s=DSScreen(NO,0);Observe(f,s);PGOperate *op=Choice(model,s);[f prepareOperate:op screen:s];[f finishStep];
                if([mode isEqual:@"source_boundary"]) {s.source=@"stub";Observe(f,s);}
                else if([mode isEqual:@"protected_boundary"])
                {
                    s=CoreScreen(@"Generic.Protected",@[CoreNode(@"subscribe",@"Subscribe premium $9.99 per month",20)]);
                    s.fingerprint=0x1234;
                    PGOverlayDecision *d=[[PGOverlayGate new] decisionForScreen:s application:app];
                    Check(d.action!=PGOverlayActionNone,@"Actual gate must retain the protected scene boundary");[f observeProtectedDecision:d];
                }
                else [f observeForeground:PGForegroundWatchWait state:XCUIApplicationStateRunningBackground recovery:PGAppWatchRecoveryNone];
                Check(f.pendingOperate==nil && PGTestTapCount==0 && model.pendingPlanningExecutionID.length==0,
                    @"Source/protected/foreground boundary cancels old intent without input authority");
            }
            row[@"passed"]=@YES;
        }
        @catch(NSException *e) {row[@"passed"]=@NO;row[@"reason"]=e.reason ?: e.name;}
        row[@"trace"]=trace;row[@"events"]=log.rows ?: @[];row[@"injections"]=@(PGTestTapCount);
        row[@"prepare_failures"]=@(DSEvents(log,@"preparation_budget",@"stage",@"cancelled"));
        row[@"prepare_exhaustions"]=@(DSEvents(log,@"preparation_budget",@"stage",@"exhausted"));
        row[@"coordinate_queries"]=@(app.coordinateQueries);row[@"binding_queries"]=@(PGTestQueryCount);
        row[@"metrics"]=[log.anomalies fields][@"anomalies"] ?: @{};[rows addObject:row];
        [log finish];[[NSFileManager defaultManager] removeItemAtPath:dir error:NULL];
    }
    return rows;
}
