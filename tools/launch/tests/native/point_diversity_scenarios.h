#pragma once

// These tests keep page/action identity literal. Fairness is a bounded ordinary
// ranking preference, never an inference that two controls are the same target.
static PGRouteScenario *PDSetup(void)
{
    PGResetTestTransport();PGRouteScenario *r=[PGRouteScenario new];
    r.directory=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    r.log=[[PGPreparationLog alloc] initWithDirectory:r.directory];r.log.clock=^NSTimeInterval{return PGTestUptime;};
    r.model=[PGModel new];r.model.skipRestart=YES;[r.model setValue:[PGCandidateDeterministicSelector new] forKey:@"selector"];
    r.mix=[[PGRouteGestureFixture alloc] initWithRatios:@{}];r.model.selector.gestures=r.mix;
    r.feedback=[[PGExplorationFeedback alloc] initWithModel:r.model log:r.log clock:r.log.clock];
    r.policy=[[PGExecutionPolicy alloc] initWithAllowsRestart:NO];r.gate=[PGOverlayGate new];r.gate.allowsRestart=NO;
    r.app=[PGIdentityApplicationFixture new];r.app.state=XCUIApplicationStateRunningForeground;r.app.queryFixture=[PGIdentityQueryFixture new];
    return r;
}
static PGElementNode *PDNode(NSString *label,NSInteger x)
{return CoreNode(@"",label,x);}
static void PDPlay(PGRouteScenario *r,PGOperate *op,PGStepScreen *s)
{BFFReady(r.feedback,op,s,r.app,r.policy,r.gate);CoreInject(r.feedback,op,s,r.log,NO);}
static PGExecutionReceipt *PDReceiptOnly(PGRouteScenario *r,PGOperate *op,PGStepScreen *s)
{
    XCUIApplication *app=[XCUIApplication new];app.state=XCUIApplicationStateRunningForeground;
    PGElementNode *source=[PGElementQuery nodeForOperate:op inNodes:s.nodes];Check(source!=nil,@"Delayed callback needs a real current target");
    XCUIElement *live=[XCUIElement new];live.exists=YES;live.enabled=YES;live.elementType=XCUIElementTypeButton;
    live.identifier=source.identifier;live.label=source.label;live.frame=CGRectMake(source.rect.left,source.rect.top,source.rect.width,source.rect.height);
    PGTestElements=@[live];PGTestSnapshotNodes=s.nodes;PGExecutionReceipt *receipt=nil;
    PGOperateResult result=[PGOperatePlayer traceOperate:op nodes:s.nodes inApp:app cases:nil log:r.log timeoutMillis:8000
        resolveElement:YES screen:s.screenSize policy:r.policy receipt:&receipt];
    Check(result==PGOperateResultSuccess && receipt.injectionAttempted,@"Model boundary test uses a real Player receipt, not invented success evidence");return receipt;
}
static NSArray *PGPointDiversityScenarios(void)
{
    NSMutableArray *rows=[NSMutableArray new];
    NSArray *modes=@[@"changed_label",@"changed_identifier",@"single_candidate",@"zero_input",@"duplicate_receipt",
        @"protected_boundary",@"source_boundary",@"unknown_boundary",@"other_activity",@"other_controller",@"moved_region",
        @"anonymous",@"row_owned",@"duplicate_region",@"preparation_first",@"nonpoint_drag",@"nonpoint_long_press",
        @"bounded_aging",@"new_semantics_remain_untried",@"recorded_collection_change",@"legacy_nil_receipt",
        @"value_unknown",@"waiting_preserves",@"frontier_before_frequency",@"within_three_points",@"observation_does_not_drift",
        @"preparation_moves",@"unmapped_aging",@"split_region",@"accepted_stale_unknown"];
    for(NSString *mode in modes)
    {
        PGRouteScenario *r=nil;NSMutableDictionary *row=[@{@"name":[@"point_diversity_" stringByAppendingString:mode]} mutableCopy];
        @try
        {
            r=PDSetup();PGElementNode *a=PDNode(@"Initial control",20),*b=PDNode(@"Another branch",220);
            r.home=CoreScreen(@"Generic.Ordinary",@[a,b]);
            PGElementNode *next=PDNode(@"Changed control",20),*other=PDNode(@"Another branch",220);
            r.detail=CoreScreen(r.home.activity,@[next,other]);
            if([mode isEqual:@"split_region"])
            {
                a.rect=(PGElementRect){23,200,80,44};PGElementNode *split=PDNode(@"Different new control",26);
                r.detail.nodes=@[next,split,other];
            }
            if([mode isEqual:@"value_unknown"])
            {
                next.label=a.label;
                PGElementNode *v=PDNode(@"State value",120);v.type=@"Switch";v.clickable=v.interactive=NO;v.enabled=@NO;v.value=@"0";
                PGElementNode *u=PDNode(@"State value",120);u.type=@"Switch";u.clickable=u.interactive=NO;u.enabled=@NO;u.value=nil;
                r.home.nodes=@[a,b,v];r.detail.nodes=@[next,other,u];
            }
            if([mode isEqual:@"changed_identifier"] || [mode isEqual:@"new_semantics_remain_untried"])
            {a.identifier=@"first.semantic";next.identifier=@"different.semantic";}
            if([mode isEqual:@"anonymous"]) {a.label=@"";a.identifier=@"anonymous.original";next.identifier=@"";next.label=@"";next.type=@"Image";}
            if([mode isEqual:@"row_owned"])
            {
                PGElementNode *cell=PDNode(@"Original row",0);cell.type=@"Cell";cell.clickable=cell.interactive=NO;cell.rect=(PGElementRect){0,180,110,80};
                PGElementNode *cell2=PDNode(@"Next row",0);cell2.type=@"Cell";cell2.clickable=cell2.interactive=NO;cell2.rect=cell.rect;
                r.home.nodes=@[a,b,cell];r.detail.nodes=@[next,other,cell2];
            }
            if([mode isEqual:@"recorded_collection_change"])
            {
                NSString *path=NSProcessInfo.processInfo.environment[@"PEREGRINE_POINT_DIVERSITY_FIXTURE"];
                NSDictionary *d=path?[NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:path] options:0 error:NULL]:nil;
                Check([d[@"frames"] count]==2,@"Both unchanged original device frames must be supplied");
                r.home=SCScreen(d[@"frames"][0]);r.detail=SCScreen(d[@"frames"][1]);a=next=other=nil;
                for(PGElementNode *n in r.home.nodes) if([n.label isEqual:@"icon_drama_collected"]) a=n;
                for(PGElementNode *n in r.detail.nodes)
                {if([n.label isEqual:@"icon_drama_uncollected"]) next=n;if([n.label isEqual:@"icon_playlist"]) other=n;}
                Check(a && next && other,@"Exact original collection transition and ordinary alternative are present");
            }
            RSObserve(r,r.home);CPBias(r.model,r.home,a,b);r.model.selector.target=a.identifier.length?a.identifier:a.label;
            PGOperate *first=Choice(r.model,r.home);Check([PGElementQuery nodeForOperate:first inNodes:r.home.nodes]==a,@"Setup selects its real current source target");
            PGExecutionReceipt *receipt=nil;
            if([mode isEqual:@"legacy_nil_receipt"])
            {BFFReady(r.feedback,first,r.home,r.app,r.policy,r.gate);[r.feedback noteExecution:first result:PGOperateResultSuccess screen:r.home receipt:nil];[r.feedback finishStep];}
            else if([mode isEqual:@"zero_input"])
            {BFFReady(r.feedback,first,r.home,r.app,r.policy,r.gate);receipt=CoreInject(r.feedback,first,r.home,r.log,YES);}
            else if([mode isEqual:@"preparation_moves"])
            {
                Check([r.feedback prepareOperate:first screen:r.home]==PGTargetReadinessWait,@"Selection starts at the original region");
                [r.feedback finishStep];a.rect=(PGElementRect){23,200,80,44};RSObserve(r,r.home);
                Check([r.feedback prepareOperate:first screen:r.home]==PGTargetReadinessReady && first.rect.left==23,@"Readiness must update the actual request to the new admitted source");
                receipt=CoreInject(r.feedback,first,r.home,r.log,NO);next.rect=(PGElementRect){26,200,80,44};
            }
            else
            {BFFReady(r.feedback,first,r.home,r.app,r.policy,r.gate);receipt=CoreInject(r.feedback,first,r.home,r.log,NO);}
            r.model.selector.target=nil;
            if([mode isEqual:@"duplicate_receipt"])
                for(NSUInteger i=0;i<8;i++) [r.feedback noteExecution:first result:PGOperateResultSuccess screen:r.home receipt:receipt];
            if([mode isEqual:@"other_activity"]) r.detail.activity=@"Generic.Different";
            if([mode isEqual:@"other_controller"]) next.controller=@"Different.Controller";
            if([mode isEqual:@"moved_region"]) next.rect=(PGElementRect){100,300,80,44};
            if([mode isEqual:@"within_three_points"]) next.rect=(PGElementRect){23,200,80,44};
            if([mode isEqual:@"observation_does_not_drift"])
            {
                PGElementNode *middle=PDNode(next.label,23);PGStepScreen *s=CoreScreen(r.home.activity,@[middle,PDNode(other.label,220)]);
                RSObserve(r,s);[r.feedback finishStep];RSObserve(r,s);[r.feedback finishStep];
                next.rect=(PGElementRect){26,200,80,44};
            }
            if([mode isEqual:@"protected_boundary"])
            {PGOverlayDecision *d=[PGOverlayDecision new];d.action=PGOverlayActionOperate;d.outcomeScene=@"paywall";[r.feedback observeProtectedDecision:d];}
            if([mode isEqual:@"source_boundary"]) r.detail.source=@"stub";
            if([mode isEqual:@"unknown_boundary"])
            {PGStepScreen *unknown=CoreScreen(r.home.activity,@[]);unknown.source=@"unknown";Observe(r.feedback,unknown);[r.feedback finishStep];}
            if([mode isEqual:@"single_candidate"]) r.detail.nodes=@[next];
            if([mode isEqual:@"duplicate_region"])
            {PGElementNode *duplicate=PDNode(@"Another named control here",next.rect.left);duplicate.rect=next.rect;r.detail.nodes=@[next,duplicate,other];}
            if([mode isEqual:@"preparation_first"])
            {PGElementNode *cover=PDNode(@"Disabled independent cover",other.rect.left);cover.rect=other.rect;cover.enabled=@NO;r.detail.nodes=@[next,other,cover];}
            if([@[@"bounded_aging",@"unmapped_aging"] containsObject:mode])
            {
                // Thirty-two actual point inputs age the first region;
                // repeated observations or requests do not manufacture age.
                for(NSUInteger i=0;i<32;i++)
                {
                    PGElementNode *n=PDNode([NSString stringWithFormat:@"Intervening %lu",(unsigned long)i],40+(i%4)*30);n.rect=(PGElementRect){40+(NSInteger)(i%4)*30,400+(NSInteger)(i%4)*50,80,44};
                    if([mode isEqual:@"unmapped_aging"]) {n.label=@"";n.type=@"Image";n.rect=(PGElementRect){20+(NSInteger)(i%8)*40,400+(NSInteger)(i/8)*40,24,24};}
                    PGStepScreen *s=CoreScreen(r.home.activity,@[n]);RSObserve(r,s);[r.feedback finishStep];RSObserve(r,s);
                    PGOperate *request=Choice(r.model,s);
                    if(i>=30) Check([r.log.rows.lastObject[@"point_region_history"] unsignedIntegerValue]==MIN(32,i+1),@"The event window has exact 31/32 boundaries and preserves repeated slots");
                    PDPlay(r,request,s);
                }
            }
            RSObserve(r,r.detail);
            if([mode isEqual:@"waiting_preserves"]) Check(!Choice(r.model,r.detail).act.length,@"One changed frame cannot select or age history before its bounded observation completes");
            [r.feedback finishStep];RSObserve(r,r.detail);
            if(![@[@"row_owned",@"value_unknown"] containsObject:mode])
                Check(![first.stateID isEqual:r.model.planningState.pageKey],@"The distinct current page must retain its own strong identity");
            CPBias(r.model,r.detail,next,other);
            // Isolate ambiguity ranking. This is deliberately not a claim
            // that either coincident target can pass readiness or receive input.
            if([@[@"duplicate_region",@"split_region"] containsObject:mode]) r.model.selector.nodePreparationRejection=nil;
            if([mode isEqual:@"accepted_stale_unknown"])
            {
                PGOperate *late=Choice(r.model,r.detail);BFFReady(r.feedback,late,r.detail,r.app,r.policy,r.gate);
                PGExecutionReceipt *actual=PDReceiptOnly(r,late,r.detail);
                next=PDNode(@"Another new page",20);other=PDNode(@"Another new branch",220);r.detail=CoreScreen(r.home.activity,@[next,other]);
                // Deliberately exercise Model's accepted-current-callback
                // contract directly; this is not a Feedback freshness claim.
                [r.model observePlanningNodes:r.detail.nodes activity:r.detail.activity];
                [r.model notePlanningExecution:late succeeded:YES attempted:actual.injectionAttempted executionID:actual.executionID];
                Check(BFFCount(r.log,@"exploration_planning",@"reason",@"stale_execution")>0,@"The accepted callback reaches the Model stale-origin branch");
                CPBias(r.model,r.detail,next,other);
            }
            if([mode isEqual:@"nonpoint_drag"]) r.mix.forcedGesture=@"DRAG";
            if([mode isEqual:@"nonpoint_long_press"]) r.mix.forcedGesture=@"LONG_PRESS";
            PGOperate *choice=Choice(r.model,r.detail);PGElementNode *chosen=[PGElementQuery nodeForOperate:choice inNodes:r.detail.nodes];
            if([@[@"duplicate_receipt",@"accepted_stale_unknown",@"bounded_aging",@"unmapped_aging"] containsObject:mode])
            {
                NSUInteger expected=[mode isEqual:@"duplicate_receipt"]?1:([mode isEqual:@"accepted_stale_unknown"]?0:32);
                Check([r.log.rows.lastObject[@"point_region_history"] unsignedIntegerValue]==expected,@"Only actual distinct input events advance the bounded window; accepted unknown clears it");
            }
            if([mode isEqual:@"value_unknown"])
            {
                Check(BFFCount(r.log,@"exploration_planning",@"result",@"unknown")>0 && chosen==other,@"An actual same-page unknown result retains real attempts but clears region history");
                Check([r.log.rows.lastObject[@"point_region_history"] unsignedIntegerValue]==0,@"Unknown result outside interruptPlanning must clear weak history");
            }
            if([@[@"duplicate_region",@"split_region"] containsObject:mode])
            {
                Check([choice.text isEqual:next.label],@"Ambiguous current regions must retain ordinary ranking, without inheriting old pressure");
                Check([r.feedback prepareOperate:choice screen:r.detail]==PGTargetReadinessCancelled,@"Ranking without a preview never grants ambiguous input");
            }
            BOOL diversify=[@[@"changed_label",@"changed_identifier",@"duplicate_receipt",@"new_semantics_remain_untried",@"recorded_collection_change",@"nonpoint_long_press",@"waiting_preserves",@"frontier_before_frequency",@"within_three_points",@"preparation_moves"] containsObject:mode];
            Check([@[@"duplicate_region",@"split_region",@"value_unknown"] containsObject:mode] || chosen==(diversify?other:next),[NSString stringWithFormat:@"%@ must %@ an actual recent point region only when eligible alternatives remain; got %@",mode,diversify?@"deprioritize":@"retain",chosen.label]);
            if(diversify)
            {
                NSString *idNext=[r.model.planningState actionKeyForNode:next];
                PGState *state=[r.model.graph stateForKey:r.model.planningState.pageKey activity:r.detail.activity created:NULL];
                Check([[r.model.graph unexploredActionIDsForState:state] containsObject:idNext],@"Weak region ranking cannot mark a new semantic control attempted");
                Check(![choice.actionID isEqual:first.actionID],@"New input retains current identity rather than an old region action");
                if([mode isEqual:@"frontier_before_frequency"])
                {
                    PDPlay(r,choice,r.detail);RSObserve(r,r.detail);
                    Check([PGElementQuery nodeForOperate:Choice(r.model,r.detail) inNodes:r.detail.nodes]==next,@"A lower-frequency target outside the current frontier cannot suppress its only remaining target");
                }
                else
                {
                    // A deliberately restricted one-candidate task remains usable.
                    [r.model cancelUninjectedOperate:choice];r.model.selector.target=next.identifier.length?next.identifier:next.label;
                    Check([PGElementQuery nodeForOperate:Choice(r.model,r.detail) inNodes:r.detail.nodes]==next,@"An explicit remaining target cannot be hidden by diversity");
                }
            }
            row[@"passed"]=@YES;
        }
        @catch(NSException *e) {row[@"passed"]=@NO;row[@"reason"]=e.reason?:e.name;}
        @finally {if(r) {row[@"events"]=r.log.rows?:@[];RSClose(r);}}
        [rows addObject:row];
    }
    PGRouteScenario *r=nil;NSMutableDictionary *row=[@{@"name":@"point_diversity_nine_control_combinations"} mutableCopy];
    @try
    {
        r=PDSetup();NSMutableSet *regions=[NSMutableSet new];NSInteger previous=0;
        for(NSUInteger step=0;step<16;step++)
        {
            NSMutableArray *nodes=[NSMutableArray new];
            for(NSInteger i=0;i<9;i++)
            {
                PGElementNode *n=PDNode([NSString stringWithFormat:@"Control %ld revision %lu",(long)i,i==previous?(unsigned long)step:0],20+(i%3)*120);
                n.rect=(PGElementRect){20+(i%3)*120,180+(i/3)*100,80,44};[nodes addObject:n];
            }
            PGStepScreen *s=CoreScreen(@"Generic.Combinations",nodes);RSObserve(r,s);[r.feedback finishStep];RSObserve(r,s);
            CPBias(r.model,s,nodes[previous],nil);PGOperate *op=Choice(r.model,s);
            PGElementNode *chosen=[PGElementQuery nodeForOperate:op inNodes:nodes];Check(chosen!=nil,@"Every combination must retain a real current target");
            previous=[nodes indexOfObjectIdenticalTo:chosen];[regions addObject:@(previous)];PDPlay(r,op,s);
            if(step==8) Check(regions.count==9,@"Nine eligible point regions must all receive actual input before combination novelty repeats one; a four-event cooldown is insufficient");
        }
        row[@"passed"]=@YES;row[@"distinct_actual_regions"]=@(regions.count);row[@"actual_inputs"]=@16;
    }
    @catch(NSException *e) {row[@"passed"]=@NO;row[@"reason"]=e.reason?:e.name;}
    @finally {if(r) {row[@"events"]=r.log.rows?:@[];RSClose(r);}}
    [rows addObject:row];
    return rows;
}
