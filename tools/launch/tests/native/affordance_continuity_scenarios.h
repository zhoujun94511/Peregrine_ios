// Ranking only: actual ordinary admission, input, receipt, two-frame result,
// frontier selection and final Player. These are host-constructed observations,
// not a claim that an overlapping rectangle proves a modal touch receiver.
static PGRouteScenario *ACSetup(NSString *mode, PGExecutionReceipt **receipt)
{
    PGResetTestTransport();PGRouteScenario *r=[PGRouteScenario new];
    r.directory=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    r.log=[[PGPreparationLog alloc] initWithDirectory:r.directory];r.log.clock=^NSTimeInterval{return PGTestUptime;};
    r.model=[PGModel new];r.model.skipRestart=YES;[r.model setValue:[PGCandidateDeterministicSelector new] forKey:@"selector"];
    r.mix=[[PGRouteGestureFixture alloc] initWithRatios:@{}];r.model.selector.gestures=r.mix;
    r.feedback=[[PGExplorationFeedback alloc] initWithModel:r.model log:r.log clock:r.log.clock];
    r.policy=[[PGExecutionPolicy alloc] initWithAllowsRestart:NO];r.gate=[PGOverlayGate new];r.gate.allowsRestart=NO;
    r.app=[PGIdentityApplicationFixture new];r.app.state=XCUIApplicationStateRunningForeground;r.app.queryFixture=[PGIdentityQueryFixture new];
    NSMutableArray *base=[NSMutableArray new];
    for(NSUInteger i=0;i<7;i++)
    {
        PGElementNode *n=CoreNode([NSString stringWithFormat:@"existing.%lu",(unsigned long)i],
            [NSString stringWithFormat:@"Open library section number %lu",(unsigned long)i],20);
        n.rect=(PGElementRect){20+(i%3)*120,180+(i/3)*80,80,44};[base addObject:n];
    }
    r.home=CoreScreen(@"Generic.Context",base);
    if([mode isEqual:@"unknown_value"])
    {
        PGElementNode *status=CoreNode(@"status.value",@"Current status value",10);status.type=@"Switch";status.value=@"0";
        status.enabled=@NO;status.clickable=status.interactive=NO;[base addObject:status];
    }
    if([mode isEqual:@"badge_context_change"]) {PGElementNode *n=base[1];n.label=@"Inbox (1)";n.value=@"1";}
    PGElementNode *a=CoreNode(@"panel.confirm",@"Apply selection and return",20),*b=CoreNode(@"panel.details",@"Inspect additional information",220);
    a.rect=(PGElementRect){20,600,100,44};b.rect=(PGElementRect){220,600,100,44};
    if([mode isEqual:@"anonymous"])
    {a.identifier=b.identifier=@"";a.label=b.label=@"";a.type=b.type=@"Image";}
    if([mode isEqual:@"duplicate_named"]) {b.identifier=a.identifier;b.label=a.label;}
    NSMutableArray *expanded=[[base arrayByAddingObjectsFromArray:@[a,b]] mutableCopy];
    if([mode isEqual:@"capacity"])
    {
        expanded=[base mutableCopy];
        for(NSUInteger i=0;i<32;i++)
        {
            PGElementNode *n=CoreNode([NSString stringWithFormat:@"panel.B.%lu",(unsigned long)i],
                [NSString stringWithFormat:@"Inspect new content section B %lu",(unsigned long)i],20);
            n.rect=(PGElementRect){20+(i%10)*35,430+(i/10)*12,32,10};[expanded addObject:n];
        }
    }
    if([mode isEqual:@"preparation_first"])
    {
        PGElementNode *ca=CoreNode(@"cover.first",@"Temporarily unavailable control",20),*cb=CoreNode(@"cover.second",@"Another unavailable control",220);
        ca.rect=a.rect;cb.rect=b.rect;ca.enabled=cb.enabled=@NO;[expanded addObjectsFromArray:@[ca,cb]];
    }
    if([mode isEqual:@"badge_context_change"])
        for(NSUInteger i=0;i<2;i++) {PGElementNode *n=CoreNode([NSString stringWithFormat:@"page.anchor.%lu",(unsigned long)i],
            [NSString stringWithFormat:@"Stable heading %lu",(unsigned long)i],20+i*160);n.type=@"StaticText";n.clickable=n.interactive=NO;[expanded addObject:n];}
    r.detail=CoreScreen([mode isEqual:@"cross_activity"]?@"Generic.OtherContext":r.home.activity,expanded);
    RSObserve(r,r.home);CPBias(r.model,r.home,base[0],base[1]);r.learned=Choice(r.model,r.home);
    if([mode isEqual:@"zero_input"])
    {
        BFFReady(r.feedback,r.learned,r.home,r.app,r.policy,r.gate);r.app.queryFixture.elements=@[BFFLive(r.learned,r.home)];
        PGTestQueryMillis=3;PGOperateResult result;
        *receipt=BFFPlay(r.feedback,r.model,r.learned,r.home,r.app,r.policy,r.log,2,&result);PGTestQueryMillis=0;
        Check(!(*receipt).injectionAttempted && result==PGOperateResultTargetNotFound,@"Use a real zero-input budget denial");
    }
    else *receipt=RSPlay(r,r.learned,r.home);
    RSObserve(r,r.detail);[r.feedback finishStep];
    if([mode isEqual:@"intermediate_window"]) {RSObserve(r,r.home);[r.feedback finishStep];}
    if(![mode isEqual:@"single_frame"]) RSObserve(r,r.detail);
    return r;
}
static NSDictionary *ACCapacityScenario(void)
{
    PGRouteScenario *r=nil;NSMutableDictionary *row=[@{@"name":@"affordance_continuity_capacity_fallback"} mutableCopy];
    @try
    {
        PGExecutionReceipt *receipt=nil;r=ACSetup(@"capacity",&receipt);
        PGElementNode *inherited=r.detail.nodes[1];
        PGStepScreen *current=r.detail;
        // Exercise 512 actual scheduling/cancellation calls on small screens.
        // Each family change is earned by real Player input and two observations;
        // no request history, graph edge or execution receipt is seeded.
        for(NSUInteger family=0;family<16;family++)
        {
            CPBias(r.model,current,inherited,current.nodes[7]);
            NSInteger taps=PGTestTapCount;
            for(NSUInteger i=0;i<32;i++)
            {
                PGOperate *request=Choice(r.model,current);
                Check([[PGElementQuery nodeForOperate:request inNodes:current.nodes].identifier hasPrefix:@"panel."],
                    @"Each unrequested new target retains its one priority opportunity");
                [r.model cancelUninjectedOperate:request];
            }
            Check(PGTestTapCount==taps,@"Scheduling/cancellation cannot inject");
            if(family==15) break;
            NSMutableArray *next=[[current.nodes subarrayWithRange:NSMakeRange(0,7)] mutableCopy];
            for(NSUInteger i=0;i<(family==14?33:32);i++)
            {
                PGElementNode *n=CoreNode([NSString stringWithFormat:@"panel.family.%lu.%lu",(unsigned long)family,(unsigned long)i],
                    [NSString stringWithFormat:@"Inspect new content family %lu section %lu",(unsigned long)family,(unsigned long)i],20);
                n.rect=(PGElementRect){20+(i%8)*44,430+(i/8)*44,32,32};[next addObject:n];
            }
            PGStepScreen *other=CoreScreen(current.activity,next);
            // Earn the next family through an explicit current setup target;
            // leave the inherited control unattempted for the saturation
            // assertion. Learned score alone is not an execution instruction.
            PGElementNode *entry=current.nodes[0];r.model.selector.target=entry.identifier;
            RCEarn(r,current,entry,inherited,other,0);r.model.selector.target=nil;current=other;
        }
        PGElementNode *chosen=[PGElementQuery nodeForOperate:Choice(r.model,current) inNodes:current.nodes];
        Check(chosen==inherited,@"At request capacity, ordinary ranking must resume instead of FIFO-recharging exclusive preference");
        row[@"passed"]=@YES;row[@"cancelled_requests"]=@512;
    }
    @catch(NSException *e) {row[@"passed"]=@NO;row[@"reason"]=e.reason?:e.name;}
    @finally {if(r) RSClose(r);}
    return row;
}
static NSArray *PGAffordanceContinuityScenarios(void)
{
    NSMutableArray *rows=[NSMutableArray new];
    [rows addObject:ACCapacityScenario()];
    for(NSString *mode in @[@"new_control_first",@"inherited_still_available",@"after_attempt_no_starvation",@"preparation_first",
        @"source_interrupt",@"protected_interrupt",@"zero_input",@"single_frame",@"duplicate_receipt",@"cross_activity",@"anonymous",@"duplicate_named",
        @"zero_refusals_no_starvation",@"intermediate_window",@"unknown_value",@"badge_context_change"])
    {
        PGRouteScenario *r=nil;NSMutableDictionary *row=[@{@"name":[@"affordance_continuity_" stringByAppendingString:mode]} mutableCopy];
        @try
        {
            PGExecutionReceipt *receipt=nil;r=ACSetup(mode,&receipt);
            if([mode isEqual:@"single_frame"])
            {
                PGOperate *waiting=Choice(r.model,r.detail);
                Check(!waiting.act.length,@"One changed frame must retain the finite observation window without a new input");
            }
            else
            {
                BOOL preference=[@[@"new_control_first",@"inherited_still_available",@"after_attempt_no_starvation",@"duplicate_receipt",@"zero_refusals_no_starvation",@"unknown_value",@"badge_context_change"] containsObject:mode];
                if([mode isEqual:@"source_interrupt"])
                {
                    PGStepScreen *stub=CoreScreen(r.detail.activity,r.detail.nodes);stub.source=@"stub";
                    RSObserve(r,stub);[r.feedback finishStep];RSObserve(r,r.detail);
                }
                if([mode isEqual:@"protected_interrupt"])
                {
                    PGStepScreen *paywall=CoreScreen(@"Generic.Paywall",@[CoreNode(@"subscribe",@"Subscribe",20)]);
                    Check(!BQObserve(r.feedback,paywall,r.app,r.policy,r.gate),@"Actual protected Gate must consume the page");
                    BOOL admitted=NO;
                    for(NSUInteger i=0;i<3&&!admitted;i++) {PGTestUptime+=.2;admitted=BQObserve(r.feedback,r.detail,r.app,r.policy,r.gate);[r.feedback finishStep];}
                    Check(admitted,@"Resume only after actual ordinary exit admission");
                }
                if([mode isEqual:@"duplicate_receipt"])
                    [r.feedback noteExecution:r.learned result:PGOperateResultSuccess screen:r.home receipt:receipt];
                PGElementNode *old=r.detail.nodes[1],*a=nil,*b=nil;
                for(PGElementNode *n in r.detail.nodes) {if([n.identifier isEqual:@"panel.confirm"]) a=n;if([n.identifier isEqual:@"panel.details"]) b=n;}
                if(!a) a=r.detail.nodes[7];if(!b) b=r.detail.nodes[8];
                if([mode isEqual:@"preparation_first"])
                {
                    // Covers were present in the confirmed destination. Do not
                    // accidentally clear the very contrast this is verifying.
                    if(NSClassFromString(@"PGExplorationContrast")) Check([r.model valueForKey:@"planningContrast"]!=nil,@"Preparation comparison must retain its confirmed contrast");
                }
                CPBias(r.model,r.detail,old,a);PGOperate *next=Choice(r.model,r.detail);
                PGElementNode *chosen=[PGElementQuery nodeForOperate:next inNodes:r.detail.nodes];
                if(preference) Check(chosen==a || chosen==b,@"A confirmed same-activity structural change must prioritize new named controls over inherited frontiers");
                else Check(chosen==old,@"Unknown, interrupted, ambiguous or unpreparable contrast must retain the original eligible preference");
                PGState *state=[r.model valueForKey:@"planningGraphState"];
                if([mode isEqual:@"inherited_still_available"])
                    Check([[r.model.graph unexploredActionIDsForState:state] containsObject:[r.model.planningState actionKeyForNode:old]],
                        @"Preference cannot mark an inherited untried target as attempted or remove its frontier");
                if([mode isEqual:@"zero_refusals_no_starvation"])
                {
                    for(NSUInteger i=0;i<2;i++)
                    {
                        PGElementNode *selected=[PGElementQuery nodeForOperate:next inNodes:r.detail.nodes];
                        Check(selected==a || selected==b,@"Exercise real new-target refusals before comparing the inherited frontier");
                        BFFReady(r.feedback,next,r.detail,r.app,r.policy,r.gate);r.app.queryFixture.predicate=nil;
                        r.app.queryFixture.elements=@[BFFLive(next,r.detail)];PGTestQueryMillis=3;PGOperateResult result;
                        PGExecutionReceipt *refusal=BFFPlay(r.feedback,r.model,next,r.detail,r.app,r.policy,r.log,2,&result);PGTestQueryMillis=0;
                        Check(result==PGOperateResultTargetNotFound && !refusal.injectionAttempted,@"Budget refusal must be an actual zero-input production receipt");
                        PGTestUptime+=3;RSObserve(r,r.detail);CPBias(r.model,r.detail,old,a);next=Choice(r.model,r.detail);
                    }
                    Check([PGElementQuery nodeForOperate:next inNodes:r.detail.nodes]==old,@"Existing cooldown must let inherited exploration proceed when both preferred targets refuse");
                    RSPlay(r,next,r.detail);RSObserve(r,r.home);[r.feedback finishStep];RSObserve(r,r.home);
                    RCEarn(r,r.home,r.home.nodes[2],r.home.nodes[3],r.detail,0);
                    PGElementNode *untried=r.detail.nodes[3];CPBias(r.model,r.detail,untried,a);
                    Check([PGElementQuery nodeForOperate:Choice(r.model,r.detail) inNodes:r.detail.nodes]==untried,
                        @"Reentering the same family cannot recharge zero-input preference requests and starve inherited work");
                }
                if([mode isEqual:@"unknown_value"])
                {
                    RSPlay(r,next,r.detail);
                    for(PGElementNode *n in r.detail.nodes) if([n.identifier isEqual:@"status.value"]) n.value=nil;
                    RSObserve(r,r.detail);Check([r.model.planningOutcome[@"result"] isEqual:@"unknown"],@"Unknown result must be real, not an explicit interruption fixture");
                    CPBias(r.model,r.detail,old,a);
                    Check([PGElementQuery nodeForOperate:Choice(r.model,r.detail) inNodes:r.detail.nodes]==old,@"Unknown result cannot continue a prior confirmed contrast");
                }
                if([mode isEqual:@"after_attempt_no_starvation"] || [mode isEqual:@"new_control_first"])
                {
                    NSUInteger edges=r.model.graph.transitions.count;RSPlay(r,next,r.detail);RSObserve(r,r.detail);
                    Check(r.model.graph.transitions.count==edges,@"A real unchanged input cannot fabricate a navigation edge");
                    if([mode isEqual:@"after_attempt_no_starvation"])
                    {
                        CPBias(r.model,r.detail,old,a);PGOperate *second=Choice(r.model,r.detail);
                        PGElementNode *other=[PGElementQuery nodeForOperate:second inNodes:r.detail.nodes];
                        Check(other==a || other==b,@"The other untried new target must remain preferred");
                        RSPlay(r,second,r.detail);RSObserve(r,r.detail);CPBias(r.model,r.detail,old,a);
                        Check([PGElementQuery nodeForOperate:Choice(r.model,r.detail) inNodes:r.detail.nodes]==old,
                            @"After new targets are actually attempted, inherited exploration must resume");
                    }
                }
                if([mode isEqual:@"zero_input"]) Check(r.model.graph.transitions.count==0,@"Zero input must not create a transition or contrast authority");
            }
            row[@"passed"]=@YES;
        }
        @catch(NSException *e) {row[@"passed"]=@NO;row[@"reason"]=e.reason ?: e.name;}
        @finally {if(r) RSClose(r);}
        [rows addObject:row];
    }
    return rows;
}
