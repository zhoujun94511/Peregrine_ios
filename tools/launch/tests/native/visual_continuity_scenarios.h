// Real Feedback/Choice/Model/Player; normalized observations and transport are
// host fixtures. Coarse input repetition is never semantic page/coverage proof.
static PGStepScreen *VCVisual(NSUInteger index, NSInteger x)
{
    PGStepScreen *s=CoreScreen(@"Generic.Visual",@[CoreNode(@"",@"",x)]);
    s.source=@"screenshot";s.usePoints=NO;s.hierarchyInspected=NO;
    s.nodes[0].type=@"Image";s.nodes[0].rect=(PGElementRect){x,300,30,44};
    s.fingerprint=index+1;s.observationID=NSUUID.UUID.UUIDString;return s;
}
static PGOperate *VCChoice(PGModel *m,PGStepScreen *s)
{
    return [PGOperateChoice operateForScreenshotNodes:s.nodes model:m preference:nil activity:s.activity
        pixels:s.pixelSize screen:s.screenSize];
}
static PGExecutionReceipt *VCInject(PGExplorationFeedback *f,PGOperate *op,PGStepScreen *s,PGPreparationLog *log)
{
    Check([f prepareOperate:op screen:s]==PGTargetReadinessReady,@"Ordinary pixel input still passes its production preparation boundary");
    XCUIApplication *app=[XCUIApplication new];app.state=XCUIApplicationStateRunningForeground;
    PGExecutionReceipt *receipt=nil;
    PGOperateResult result=[PGOperatePlayer traceOperate:op nodes:s.nodes inApp:app cases:nil log:log timeoutMillis:8000
        resolveElement:NO screen:s.screenSize policy:[[PGExecutionPolicy alloc] initWithAllowsRestart:NO] receipt:&receipt];
    Check(result==PGOperateResultSuccess && receipt.injectionAttempted,@"The host transport must return a real attempted Player receipt");
    [f noteExecution:op result:result screen:s receipt:receipt];return receipt;
}
static NSUInteger VCEvents(PGPreparationLog *log,NSString *phase)
{
    NSUInteger n=0;for(NSDictionary *row in log.rows)
        if([row[@"event_type"] isEqual:@"visual_exploration"] && [row[@"phase"] isEqual:phase]) n++;
    return n;
}
static NSArray *PGVisualContinuityScenarios(void)
{
    NSMutableArray *rows=[NSMutableArray new];
    for(NSString *mode in @[@"cold_choice_not_graph",@"cold_attempt_not_graph",@"unknown_no_learning",
        @"zero_injection",@"missing_receipt",@"duplicate_receipt",@"animated_single_region",
        @"two_page_pingpong",@"three_page_pingpong",@"new_regions_breadth",@"diversion_rotates",
        @"semantic_return",@"protected_boundary",@"source_boundary",@"background_receipt",
        @"failed_attempt",@"bounded_history",@"probe_verification_rotation",@"pending_diversion",
        @"unknown_semantic_outcome",@"diversion_denied"])
    {
        PGResetTestTransport();NSString *dir=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        PGPreparationLog *log=[[PGPreparationLog alloc] initWithDirectory:dir];
        PGModel *model=[PGModel new];model.skipRestart=YES;
        [model setValue:[PGCandidateDeterministicSelector new] forKey:@"selector"];
        PGExplorationFeedback *f=[[PGExplorationFeedback alloc] initWithModel:model log:log];
        @try {
            PGStepScreen *s=VCVisual(0,20);PGBlockRecovery *guard=[PGBlockRecovery new];
            if([mode hasPrefix:@"cold_"])
            {
                Observe(f,s);PGOperate *a=VCChoice(model,s);
                if([mode isEqual:@"cold_attempt_not_graph"]) VCInject(f,a,s,log);
                [f finishStep];Observe(f,VCVisual(1,200));VCChoice(model,s);
                Check(model.observedPlanning && model.graph.states.count==0 && model.graph.transitions.count==0,
                    @"A Runner starting in pixels must not use the legacy choose-to-create-graph path");
            }
            else if([mode isEqual:@"unknown_no_learning"])
            {
                Observe(f,s);PGOperate *op=VCChoice(model,s);
                id memory=[[model.selector valueForKey:@"memory"] objectForKey:op.actionID];[memory setValue:@1 forKey:@"value"];
                VCInject(f,op,s,log);[f finishStep];
                for(NSUInteger i=0;i<8;i++)
                {Observe(f,s);op=VCChoice(model,s);VCInject(f,op,s,log);[f finishStep];}
                Check(fabs([[memory valueForKey:@"value"] doubleValue]-1)<1e-9,
                    @"No semantic postcondition cannot train pixel choices toward zero or reuse rewards");
            }
            else if([@[@"zero_injection",@"missing_receipt",@"duplicate_receipt",@"background_receipt"] containsObject:mode])
            {
                PGExecutionReceipt *first=nil;
                for(NSUInteger i=0;i<7;i++)
                {
                    Observe(f,s);PGOperate *op=VCChoice(model,s);
                    Check([f guardVisualOperate:op screen:s signature:@"changing-fingerprint"]==op,
                        @"Choices and denied/missing/duplicate receipts cannot spend the real-input budget");
                    [f prepareOperate:op screen:s];
                    if([mode isEqual:@"duplicate_receipt"] && first==nil) first=VCInject(f,op,s,log);
                    else if([mode isEqual:@"missing_receipt"]) [f noteExecution:op result:PGOperateResultSuccess screen:s];
                    else {
                        PGExecutionReceipt *receipt=first ?: [[PGExecutionReceipt alloc] initWithExecutionID:NSUUID.UUID.UUIDString
                            injectionAttempted:[mode isEqual:@"background_receipt"] finalState:[mode isEqual:@"background_receipt"] ?
                            XCUIApplicationStateRunningBackground : XCUIApplicationStateRunningForeground finishedAt:1];
                        [f noteExecution:op result:PGOperateResultSkipped screen:s receipt:receipt];
                    }
                    [f finishStep];
                }
                Check(VCEvents(log,@"diversion_requested")==0,@"No diversion may be invented without enough actual ordinary inputs");
            }
            else if([mode isEqual:@"failed_attempt"])
            {
                Observe(f,s);PGOperate *op=VCChoice(model,s);PGTestInjectionFailures=1;
                [f prepareOperate:op screen:s];
                XCUIApplication *app=[XCUIApplication new];app.state=XCUIApplicationStateRunningForeground;PGExecutionReceipt *receipt=nil;
                PGOperateResult result=[PGOperatePlayer traceOperate:op nodes:s.nodes inApp:app cases:nil log:log timeoutMillis:8000
                    resolveElement:NO screen:s.screenSize policy:[[PGExecutionPolicy alloc] initWithAllowsRestart:NO] receipt:&receipt];
                Check(result==PGOperateResultExecutionFailed && receipt.injectionAttempted,@"The failed attempt is real transport evidence");
                [f noteExecution:op result:result screen:s receipt:receipt];
                Check(VCEvents(log,@"attempt")==1 && model.graph.transitions.count==0,
                    @"Attempt failure counts uncertainty, never delivered navigation or a graph edge");
            }
            else if([mode isEqual:@"unknown_semantic_outcome"])
            {
                s.source=@"corrected";s.usePoints=YES;s.hierarchyInspected=NO;s.hierarchyUnread=NO;
                s.nodes[0].type=@"Button";s.nodes[0].label=@"Original decoration";
                Observe(f,s);PGOperate *op=[PGOperate clickOnNode:s.nodes[0]];
                Check([f prepareOperate:op screen:s]==PGTargetReadinessWait,@"Unknown semantic point input still obeys local readiness");
                [f finishStep];Observe(f,s);
                Check([f prepareOperate:op screen:s]==PGTargetReadinessReady,@"A second matching ordinary observation releases only this point plan");
                CoreInject(f,op,s,log,NO);
                PGStepScreen *next=VCVisual(1,220);next.source=@"corrected";next.usePoints=YES;next.hierarchyInspected=NO;
                next.nodes[0].type=@"Button";next.nodes[0].label=@"Changed decoration";
                Observe(f,next);
                Check(model.planningState==nil && model.graph.states.count==0,@"Unknown semantics remain outside semantic planning");
                Check([log.anomalies fields][@"anomalies"][@"exploration_progress_observations"]==nil ||
                    [[log.anomalies fields][@"anomalies"][@"exploration_progress_observations"] integerValue]==0,
                    @"An unmodelled readable decoration change cannot become a progress outcome");
            }
            else {
                BOOL breadth=[mode isEqual:@"new_regions_breadth"] || [mode isEqual:@"bounded_history"];
                BOOL verification=[mode isEqual:@"probe_verification_rotation"];
                __block NSTimeInterval clock=NSProcessInfo.processInfo.systemUptime+100;
                if(verification) log.clock=^NSTimeInterval{return clock;};
                PGRecoveryProbe *probe=[[PGRecoveryProbe alloc] initWithLog:log];
                BOOL denied=[mode isEqual:@"diversion_denied"];
                NSUInteger turns=[mode isEqual:@"bounded_history"]?300:(([mode isEqual:@"diversion_rotates"] || verification || denied)?38:18);
                NSMutableArray *diversions=[NSMutableArray new];
                for(NSUInteger i=0;i<turns;i++)
                {
                    NSUInteger pages=[mode isEqual:@"three_page_pingpong"]?3:([mode isEqual:@"two_page_pingpong"]?2:1);
                    NSInteger x=breadth?(NSInteger)(10+(i%12)*30):(NSInteger)(20+(i%pages)*140);
                    s=VCVisual(i,x);
                    if(breadth) s.activity=[NSString stringWithFormat:@"Generic.Visual.%lu",(unsigned long)i];
                    if(verification) {clock+=.1;s.captureStartedAt=clock;clock+=.01;[probe observeScreen:s decision:nil foreground:YES];}
                    Observe(f,s);
                    Check([f recoveryForSignature:[NSString stringWithFormat:@"fp:%lu",(unsigned long)i] guard:guard allowsRestart:NO]==nil,
                        @"The old fingerprint ladder cannot preempt receipt-driven visual diversification");
                    PGOperate *op=VCChoice(model,s);PGOperate *chosen=[f guardVisualOperate:op screen:s signature:@"animated"];
                    if(chosen!=op) [diversions addObject:chosen.act ?: @""];
                    if(chosen!=op && [mode isEqual:@"pending_diversion"])
                        Check([f guardVisualOperate:op screen:s signature:@"other-fingerprint"]==chosen,
                            @"Re-querying without execution must preserve the exact pending diversion and log it once");
                    if(breadth) Check(chosen==op,@"A stream of distinct attempted regions/contexts retains breadth instead of premature recovery");
                    if(denied && chosen!=op && diversions.count==1)
                    {
                        Check([f prepareOperate:chosen screen:s]==PGTargetReadinessReady,@"Nonpoint diversion still reaches execution authority");
                        XCUIApplication *app=[XCUIApplication new];app.state=XCUIApplicationStateRunningForeground;
                        PGExecutionPolicy *policy=[[PGExecutionPolicy alloc] initWithAllowsRestart:NO];[policy holdForScene:@"ad"];
                        PGExecutionReceipt *receipt=nil;
                        PGOperateResult result=[PGOperatePlayer traceOperate:chosen nodes:s.nodes inApp:app cases:nil log:log timeoutMillis:8000
                            resolveElement:NO screen:s.screenSize policy:policy receipt:&receipt];
                        Check(result!=PGOperateResultSuccess && !receipt.injectionAttempted,@"A stale protected execution permit must block visual diversion before input");
                        [f noteExecution:chosen result:result screen:s receipt:receipt];
                    }
                    else VCInject(f,chosen,s,log);
                    [f finishStep];
                    if(verification && chosen!=op)
                    {
                        Check(log.recovery.awaitingObservation,@"Actual Player action must open the real Ledger episode");
                        for(NSUInteger sample=0;sample<12;sample++)
                        {
                            clock+=.6;s.captureStartedAt=clock;s.observationID=NSUUID.UUID.UUIDString;clock+=.01;
                            [probe observeScreen:s decision:nil foreground:YES];
                            if([probe shouldWaitForVerification]) {[f beginStep];[f holdForRecoveryVerificationWithScreen:s];[f finishStep];}
                        }
                        Check(!log.recovery.active && [log.recovery.lastFinishedEpisode[@"result"] isEqual:@"unknown"],
                            @"Pixels cannot confirm a successful recovery; the existing observation budget must end it as unknown");
                    }
                    if(i==8 && [@[@"semantic_return",@"protected_boundary",@"source_boundary"] containsObject:mode])
                    {
                        if([mode isEqual:@"semantic_return"]) Observe(f,CoreScreen(@"Generic.RealPage",@[CoreNode(@"real",@"Open",20)]));
                        else if([mode isEqual:@"protected_boundary"])
                        {PGOverlayDecision *d=[PGOverlayDecision new];d.action=PGOverlayActionOperate;d.outcomeScene=@"ad";d.operate=[PGOperate new];[f observeProtectedDecision:d];}
                        else {s.source=@"corrected";Observe(f,s);}
                        Observe(f,s);PGOperate *next=VCChoice(model,s);
                        Check([f guardVisualOperate:next screen:s signature:@"animated"]==next,@"A true semantic/protected/source boundary must release the local uncertainty burst");
                        break;
                    }
                }
                if([@[@"animated_single_region",@"two_page_pingpong",@"three_page_pingpong"] containsObject:mode])
                    Check(diversions.count>0 && [diversions[0] isEqual:@"SWIPE_UP"],
                        @"Animated pixels and multi-page repeated input regions must request a finite direction change");
                if([mode isEqual:@"diversion_rotates"] || verification || denied)
                    Check(diversions.count>=3 && [diversions[0] isEqual:@"SWIPE_UP"] && [diversions[1] isEqual:@"SWIPE_DOWN"] && [diversions[2] isEqual:@"BACK"],
                        @"An unresolved visual burst rotates directions instead of issuing BACK forever");
                if([mode isEqual:@"pending_diversion"])
                    Check(VCEvents(log,@"diversion_requested")==diversions.count,@"Queries cannot inflate the diversion request count");
                if([mode isEqual:@"bounded_history"])
                {
                    BOOL reachedLimit=NO;
                    for(NSDictionary *event in log.rows) if([event[@"event_type"] isEqual:@"visual_exploration"] && [event[@"phase"] isEqual:@"attempt"])
                    {
                        Check([event[@"retained_regions"] unsignedIntegerValue]<=128 && [event[@"retained_receipts"] unsignedIntegerValue]<=128,
                            @"A long run must keep both region and receipt memories bounded");
                        reachedLimit|=[event[@"retained_regions"] unsignedIntegerValue]==128;
                    }
                    Check(reachedLimit,@"The long-run fixture must actually exercise memory eviction");
                }
                Check(PGTestLaunchCount==0 && PGTestTerminateCount==0,@"Visual uncertainty cannot introduce lifecycle restarts");
                Check([mode isEqual:@"semantic_return"] || (model.graph.states.count==0 && model.graph.transitions.count==0),
                    @"Coarse input regions cannot become semantic coverage or navigation edges");
            }
            if(VCEvents(log,@"attempt") || VCEvents(log,@"diversion_result"))
            {
                NSDictionary *metrics=[log.anomalies fields][@"anomalies"];
                Check([metrics[@"visual_input_attempts"] unsignedIntegerValue]==VCEvents(log,@"attempt") &&
                    [metrics[@"visual_diversion_requests"] unsignedIntegerValue]==VCEvents(log,@"diversion_requested"),
                    @"Production aggregation must preserve actual receipt attempts and distinct diversion requests");
                if([mode isEqual:@"diversion_denied"])
                    Check([metrics[@"visual_diversion_not_injected"] unsignedIntegerValue]==1,
                        @"A denied diversion is separately counted and cannot become an attempted direction change");
            }
            [rows addObject:@{@"name":[@"visual_continuity_" stringByAppendingString:mode],@"passed":@YES,
                @"events":log.rows ?: @[],@"metrics":[log.anomalies fields][@"anomalies"] ?: @{}}];
        } @catch(NSException *ex) {
            [rows addObject:@{@"name":[@"visual_continuity_" stringByAppendingString:mode],@"passed":@NO,@"reason":ex.reason ?: ex.name,@"events":log.rows ?: @[]}];
        } @finally {[log finish];[[NSFileManager defaultManager] removeItemAtPath:dir error:NULL];}
    }
    return rows;
}
