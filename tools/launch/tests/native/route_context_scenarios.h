// Generic context changes after earned navigation. No graph seeding, fake
// receipt, replacement decision, or application vocabulary enters this suite.
static PGExecutionReceipt *RCXFailAtOrigin(PGRouteScenario *r, PGOperate **out)
{
    PGOperate *op=Choice(r.model,r.detail);if(out) *out=op;
    Check([[r.model valueForKey:@"routeExpected"] length]>0,@"Use the actual learned route to an untried remote frontier");
    PGExecutionReceipt *receipt=RSPlay(r,op,r.detail);
    for(NSUInteger i=0;i<3;i++) {[r.feedback finishStep];RSObserve(r,r.detail);}
    Check([r.model.planningOutcome[@"route_failed"] boolValue] &&
          [r.model.planningOutcome[@"result"] isEqual:@"unknown"],@"Real input and three source-page observations establish one unconfirmed route");
    Check([[[r.model valueForKey:@"routeFailures"] objectForKey:op.actionID] unsignedIntegerValue]==1,
          @"Context deferral must not pretend the existing two-failure budget has been spent");
    return receipt;
}
static void RCXNoImmediateReplay(PGRouteScenario *r, NSString *action)
{
    NSInteger inputs=PGTestTapCount;NSUInteger edges=r.model.graph.transitions.count;
    PGOperate *next=Choice(r.model,r.detail);
    Check([[r.model valueForKey:@"routeExpected"] length]==0 || ![next.actionID isEqual:action],
          @"A route with observed no effect must not repeat immediately in the same ordinary page context");
    Check(PGTestTapCount==inputs && r.model.graph.transitions.count==edges,
          @"Replanning alone cannot inject or fabricate a path");
}
static PGRouteScenario *RCXSetupExtras(NSArray<PGElementNode *> *extras)
{
    PGResetTestTransport();PGRouteScenario *r=[PGRouteScenario new];
    r.directory=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    r.log=[[PGPreparationLog alloc] initWithDirectory:r.directory];r.log.clock=^NSTimeInterval{return PGTestUptime;};
    r.model=[PGModel new];r.model.skipRestart=YES;[r.model setValue:[PGCandidateDeterministicSelector new] forKey:@"selector"];
    r.mix=[[PGRouteGestureFixture alloc] initWithRatios:@{}];r.model.selector.gestures=r.mix;
    r.feedback=[[PGExplorationFeedback alloc] initWithModel:r.model log:r.log clock:r.log.clock];
    r.policy=[[PGExecutionPolicy alloc] initWithAllowsRestart:NO];r.gate=[PGOverlayGate new];r.gate.allowsRestart=NO;
    r.app=[PGIdentityApplicationFixture new];r.app.state=XCUIApplicationStateRunningForeground;r.app.queryFixture=[PGIdentityQueryFixture new];
    PGElementNode *enter=CoreNode(@"collection.enter",@"Collection",20),*fresh=CoreNode(@"library.browse",@"Browse",220);
    PGElementNode *back=CoreNode(@"library.return",@"Library",20);
    r.home=CoreScreen(@"Generic.Library",@[enter,fresh]);r.detail=CoreScreen(@"Generic.Collection",[@[back] arrayByAddingObjectsFromArray:extras]);
    RCEarn(r,r.home,enter,fresh,r.detail,0);
    for(PGElementNode *n in extras) if(n.enabled==nil || n.enabled.boolValue)
    {
        RSObserve(r,r.detail);CPBias(r.model,r.detail,n,back);PGOperate *op=Choice(r.model,r.detail);
        Check([PGElementQuery nodeForOperate:op inNodes:r.detail.nodes]==n,@"Consume each existing extra target using actual ordinary input");
        RSPlay(r,op,r.detail);RSObserve(r,r.detail);[r.feedback finishStep];
    }
    RCEarn(r,r.detail,back,nil,r.home,0);[r.feedback interrupt];RSObserve(r,r.detail);[r.feedback finishStep];RSObserve(r,r.detail);
    return r;
}
static NSArray *PGRouteContextReviewScenarios(void)
{
    NSMutableArray *rows=[NSMutableArray new];
    for(NSString *mode in @[@"unknown_value_window",@"changed_value_window",@"different_page_window",@"frontier_while_retained"])
    {
        PGRouteScenario *r=nil;NSMutableDictionary *row=[@{@"name":[@"route_context_" stringByAppendingString:mode]} mutableCopy];
        @try
        {
            BOOL frontier=[mode isEqual:@"frontier_while_retained"];
            NSMutableArray *extras=[NSMutableArray new];
            if(frontier)
                for(NSUInteger i=1;i<10;i++)
                {
                    PGElementNode *n=CoreNode([NSString stringWithFormat:@"existing.%lu",(unsigned long)i],
                        [NSString stringWithFormat:@"Open another library section %lu",(unsigned long)i],20+(i%3)*120);
                    n.rect=(PGElementRect){20+(i%3)*120,200+(i/3)*80,80,44};[extras addObject:n];
                }
            else
            {
                PGElementNode *value=CoreNode(@"read.only.value",@"Status",220);value.type=@"Switch";value.value=@"0";
                value.enabled=@NO;value.clickable=value.interactive=NO;[extras addObject:value];
            }
            r=RCXSetupExtras(extras);PGOperate *op=Choice(r.model,r.detail);RSPlay(r,op,r.detail);
            if(frontier)
            {
                for(NSUInteger i=0;i<3;i++) {[r.feedback finishStep];RSObserve(r,r.detail);}
                NSString *origin=[r.model.planningState.pageKey copy];
                Check(BFFCount(r.log,@"exploration_planning",@"phase",@"retained")==1,@"A real no-effect route must establish the retained context first");
                PGElementNode *fresh=CoreNode(@"new.affordance",@"New target",100);fresh.rect=(PGElementRect){100,600,80,44};
                PGStepScreen *expanded=CoreScreen(r.detail.activity,[r.detail.nodes arrayByAddingObject:fresh]);RSObserve(r,expanded);
                Check([r.model.planningState.pageKey isEqual:origin],@"A small optional target preserves the same established page family");
                PGOperate *next=Choice(r.model,expanded);
                Check([PGElementQuery nodeForOperate:next inNodes:expanded.nodes]==fresh,@"A live deferred context cannot suppress an untried current frontier");
                RSPlay(r,next,expanded);RSObserve(r,expanded);
                Check(BFFCount(r.log,@"exploration_planning",@"phase",@"released")==0 &&
                    [[[r.model valueForKey:@"routeFailures"] objectForKey:op.actionID] unsignedIntegerValue]==1,
                    @"Fresh exploration neither releases deferral nor resets actual route failures");
                PGOperate *after=Choice(r.model,expanded);
                Check([[r.model valueForKey:@"routeExpected"] length]==0 || ![after.actionID isEqual:op.actionID],
                    @"The old route must remain deferred after the new frontier was actually attempted");
            }
            else
            {
                PGElementNode *value=extras.firstObject;
                if([mode isEqual:@"different_page_window"]) RSObserve(r,r.home);
                else {value.value=[mode isEqual:@"unknown_value_window"]?nil:@"1";RSObserve(r,r.detail);}
                [r.feedback finishStep];value.value=@"0";
                RSObserve(r,r.detail);[r.feedback finishStep];RSObserve(r,r.detail);
                Check([r.model.planningOutcome[@"route_failed"] boolValue],@"A mixed window still consumes exactly one actual route failure");
                Check(BFFCount(r.log,@"exploration_planning",@"phase",@"retained")==0,
                    @"A window with unknown, changed value or another page cannot be reclassified as entirely unchanged by its final frame");
            }
            row[@"passed"]=@YES;
        }
        @catch(NSException *e) {row[@"passed"]=@NO;row[@"reason"]=e.reason ?: e.name;}
        @finally {if(r) RSClose(r);}
        [rows addObject:row];
    }
    return rows;
}
static NSArray *PGRouteContextScenarios(void)
{
    NSMutableArray *rows=[NSMutableArray new];
    for(NSString *mode in @[@"same_origin",@"content_churn",@"single_frame_detour",@"stable_revisit",@"revisit_hard_budget",
        @"source_boundary",@"protected_boundary",@"duplicate_receipt",@"zero_injection",@"delayed_arrival",@"fresh_frontier"])
    {
        PGRouteScenario *r=nil;NSMutableDictionary *row=[@{@"name":[@"route_context_" stringByAppendingString:mode]} mutableCopy];
        @try
        {
            r=RSSetup(@"CLICK");
            if([mode isEqual:@"zero_injection"])
            {
                PGOperate *op=Choice(r.model,r.detail);BFFReady(r.feedback,op,r.detail,r.app,r.policy,r.gate);
                r.app.queryFixture.elements=@[BFFLive(op,r.detail)];PGTestQueryMillis=3;PGOperateResult result;
                PGExecutionReceipt *receipt=BFFPlay(r.feedback,r.model,op,r.detail,r.app,r.policy,r.log,2,&result);PGTestQueryMillis=0;
                Check(!receipt.injectionAttempted && result==PGOperateResultTargetNotFound,@"Use an actual zero-injection preparation budget refusal");
                Check(BFFCount(r.log,@"exploration_planning",@"stage",@"route_deferred")==0,@"Zero input cannot create no-effect context evidence");
            }
            else if([mode isEqual:@"delayed_arrival"])
            {
                PGOperate *op=Choice(r.model,r.detail);RSPlay(r,op,r.detail);
                RSObserve(r,r.detail);[r.feedback finishStep];RSObserve(r,r.home);[r.feedback finishStep];RSObserve(r,r.home);
                Check([r.model.planningOutcome[@"result"] isEqual:@"navigation"],@"One old frame then two stable destination frames must still confirm");
                Check(BFFCount(r.log,@"exploration_planning",@"stage",@"route_deferred")==0,@"Do not defer a delayed but confirmed route");
            }
            else
            {
                PGOperate *failed=nil;PGExecutionReceipt *receipt=RCXFailAtOrigin(r,&failed);
                if([mode isEqual:@"content_churn"])
                {
                    PGElementNode *caption=CoreNode(@"caption",@"A changing status",100);caption.type=@"StaticText";
                    caption.clickable=caption.interactive=NO;
                    PGStepScreen *changed=CoreScreen(r.detail.activity,[r.detail.nodes arrayByAddingObject:caption]);
                    for(NSUInteger i=0;i<5;i++) {PGTestUptime+=10;caption.label=[NSString stringWithFormat:@"Status %lu",(unsigned long)i];RSObserve(r,changed);[r.feedback finishStep];}
                    Check([r.model.planningState.pageKey isEqual:failed.stateID],@"Content and elapsed time do not prove a different page context");
                }
                else if([mode isEqual:@"single_frame_detour"])
                {RSObserve(r,r.home);[r.feedback finishStep];RSObserve(r,r.detail);[r.feedback finishStep];}
                else if([mode isEqual:@"source_boundary"])
                {
                    PGStepScreen *stub=CoreScreen(r.detail.activity,r.detail.nodes);stub.source=@"stub";
                    RSObserve(r,stub);[r.feedback finishStep];RSObserve(r,r.detail);[r.feedback finishStep];
                }
                else if([mode isEqual:@"protected_boundary"])
                {
                    PGStepScreen *paywall=CoreScreen(@"Generic.Paywall",@[CoreNode(@"subscription",@"Subscribe",20)]);
                    Check(!BQObserve(r.feedback,paywall,r.app,r.policy,r.gate),@"Protected scene must remain consumed by the actual Gate");
                    BOOL admitted=NO;
                    for(NSUInteger i=0;i<3&&!admitted;i++)
                    {PGTestUptime+=.2;admitted=BQObserve(r.feedback,r.detail,r.app,r.policy,r.gate);[r.feedback finishStep];}
                    Check(admitted,@"Actual protected Gate requires fresh ordinary exit observations before readmission");
                }
                else if([mode isEqual:@"duplicate_receipt"])
                {
                    [r.feedback noteExecution:failed result:PGOperateResultSuccess screen:r.detail receipt:receipt];
                    RSObserve(r,r.detail);[r.feedback finishStep];
                    Check([[[r.model valueForKey:@"routeFailures"] objectForKey:failed.actionID] unsignedIntegerValue]==1,
                        @"A duplicate receipt cannot consume another failure or renew the context");
                }
                else if([mode isEqual:@"stable_revisit"] || [mode isEqual:@"revisit_hard_budget"] || [mode isEqual:@"fresh_frontier"])
                {
                    RSObserve(r,r.home);[r.feedback finishStep];RSObserve(r,r.home);[r.feedback finishStep];
                    if([mode isEqual:@"fresh_frontier"])
                    {
                        PGOperate *fresh=Choice(r.model,r.home);
                        Check([[PGElementQuery nodeForOperate:fresh inNodes:r.home.nodes].identifier isEqual:@"library.browse"],
                            @"Deferring an old route cannot consume or suppress the untried real frontier");
                        RSPlay(r,fresh,r.home);RSObserve(r,r.home);
                    }
                    else
                    {
                        RSObserve(r,r.detail);[r.feedback finishStep];RSObserve(r,r.detail);
                        PGOperate *retry=Choice(r.model,r.detail);
                        Check([[r.model valueForKey:@"routeExpected"] length]>0 && [retry.actionID isEqual:failed.actionID],
                            @"A stable ordinary departure and revisit must permit revalidation within the real failure budget");
                        if([mode isEqual:@"stable_revisit"])
                        {
                            RSPlay(r,retry,r.detail);RSObserve(r,r.home);[r.feedback finishStep];RSObserve(r,r.home);
                            Check([r.model.planningOutcome[@"result"] isEqual:@"navigation"],@"A genuinely recovered path must still reach and confirm its target");
                        }
                        else
                        {
                            RSPlay(r,retry,r.detail);for(NSUInteger i=0;i<3;i++) {[r.feedback finishStep];RSObserve(r,r.detail);}
                            Check([[[r.model valueForKey:@"routeFailures"] objectForKey:failed.actionID] unsignedIntegerValue]==2,
                                @"Actual second failure remains a full-run hard exclusion");
                            RSObserve(r,r.home);[r.feedback finishStep];RSObserve(r,r.home);[r.feedback finishStep];
                            RSObserve(r,r.detail);[r.feedback finishStep];RSObserve(r,r.detail);RCXNoImmediateReplay(r,failed.actionID);
                        }
                    }
                }
                if(![@[@"stable_revisit",@"revisit_hard_budget",@"fresh_frontier"] containsObject:mode]) RCXNoImmediateReplay(r,failed.actionID);
            }
            row[@"passed"]=@YES;
        }
        @catch(NSException *e) {row[@"passed"]=@NO;row[@"reason"]=e.reason ?: e.name;}
        @finally {if(r) RSClose(r);}
        [rows addObject:row];
    }
    return rows;
}
