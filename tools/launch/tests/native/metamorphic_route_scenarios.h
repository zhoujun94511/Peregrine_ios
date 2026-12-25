// Relational tests through the real ordinary planning/execution/feedback chain.
// Seeds control fixture geometry/entropy, never production randomness. Only
// unique named controls in an unchanged ordinary scope qualify as layout noise.
static NSDictionary *MRRouteProjection(NSString *mutation,NSUInteger seed)
{
    PGRouteScenario *r=nil;
    @try {
        PGTestUptime=1000+seed;r=RSSetupPlus(@"CLICK",YES);
        // Read the real log; do not replace Feedback's production callback,
        // which also updates confirmed progress and preparation budgets.
        NSUInteger firstEvent=r.log.rows.count;
        NSString *origin=r.model.planningState.pageKey;
        PGElementNode *target=r.detail.nodes.firstObject;
        Check([target.identifier isEqual:@"library.return"],@"Mutation requires the same unique learned target");
        if([mutation isEqual:@"node_order"])
        {
            r.detail.nodes=r.detail.nodes.reverseObjectEnumerator.allObjects;
            [PGElementNode assignPaths:r.detail.nodes parentPath:@""];
        }
        if([mutation isEqual:@"fresh_geometry"])
        {
            PGElementRect rect=target.rect;rect.left+=1+(seed%2);rect.top+=1;target.rect=rect;
        }
        RSObserve(r,r.detail);
        Check([origin isEqual:r.model.planningState.pageKey],@"Nuisance mutation must preserve the actual origin family");
        r.mix.forcedGesture=[mutation isEqual:@"gesture_entropy"] ? @"DOUBLE_TAP" : @"CLICK";
        PGOperate *op=Choice(r.model,r.detail);
        Check([[r.model valueForKey:@"routeExpected"] length]>0 && [op.act isEqual:@"CLICK"] &&
              [op.actionID isEqual:r.learned.actionID] &&
              [[PGElementQuery nodeForOperate:op inNodes:r.detail.nodes].identifier isEqual:@"library.return"],
            @"Baseline eligibility requires an actually earned, reconstructable route, not a seeded edge");
        Check(op.rect.left==target.rect.left && op.rect.top==target.rect.top,
            @"Qualified geometry must be resolved from the current target before execution");
        PGExecutionReceipt *receipt=RSPlay(r,op,r.detail);
        NSUInteger edges=r.model.graph.transitions.count;
        NSUInteger stagnant=[[r.model valueForKey:@"stagnantAttempts"] unsignedIntegerValue];
        Check(stagnant>0,@"The real repeated route attempt must carry a nonzero no-progress budget");
        PGStepScreen *destination=r.home;
        BOOL unexpected=[mutation hasPrefix:@"unexpected_"];
        BOOL failed=unexpected || [mutation isEqual:@"unchanged_page"];
        if(unexpected)
            destination=CoreScreen([mutation isEqual:@"unexpected_same_activity"] ? r.detail.activity :
                [NSString stringWithFormat:@"Generic.Unexpected.%lu",(unsigned long)seed],
                @[CoreNode(@"unexplored.entry",@"Unexplored",110)]);
        if([mutation isEqual:@"unchanged_page"]) destination=r.detail;
        NSArray *frames=[mutation isEqual:@"late_expected"] ? @[r.detail,r.home,r.home] :
            (failed ? @[destination,destination,destination] : @[destination,destination]);
        for(NSUInteger i=0;i<frames.count;i++)
        {
            if(i) [r.feedback finishStep];RSObserve(r,frames[i]);
            if(i+1<frames.count)
                Check([r.model.pendingPlanningExecutionID isEqual:receipt.executionID] &&
                      Choice(r.model,frames[i]).act.length==0,@"Only observations, no new input, may consume the bounded wait");
            if(i==0 && [mutation isEqual:@"duplicate_receipt"])
                [r.feedback noteExecution:op result:PGOperateResultSuccess screen:r.detail receipt:receipt];
        }
        NSDictionary *outcome=[r.model.planningOutcome copy];
        Check(outcome!=nil && r.model.pendingPlanningExecutionID==nil,
            @"Both members of a pair must terminate within three observations");
        NSUInteger failures=[[[r.model valueForKey:@"routeFailures"] objectForKey:op.actionID] unsignedIntegerValue];
        NSUInteger novelty=0,outcomeEvents=0;
        for(NSUInteger i=firstEvent;i<r.log.rows.count;i++)
        {
            NSDictionary *event=r.log.rows[i];
            if(![event[@"event_type"] isEqual:@"exploration_planning"]) continue;
            if([event[@"stage"] isEqual:@"novelty"] && [@[@"page",@"edge"] containsObject:event[@"kind"]]) novelty++;
            if([event[@"stage"] isEqual:@"outcome"] && [event[@"execution_id"] isEqual:receipt.executionID]) outcomeEvents++;
        }
        Check(outcomeEvents==1,@"The actual Feedback callback must log exactly one matched final planning outcome");
        NSDictionary *projection=@{@"result":outcome[@"result"],@"route_failed":outcome[@"route_failed"],
            @"new_page":outcome[@"new_page"],@"new_edge":outcome[@"new_edge"],
            @"observations":outcome[@"observation_count"],@"stagnant_before":@(stagnant),
            @"stagnant_after":[r.model valueForKey:@"stagnantAttempts"],@"navigation_novelty":@(novelty),
            @"failures":@(failures),@"graph_delta":@(r.model.graph.transitions.count-edges),
            @"actual_act":op.act ?: @""};
        // A late duplicate cannot reopen a completed window or charge another failure.
        [r.feedback noteExecution:op result:PGOperateResultSuccess screen:r.detail receipt:receipt];
        Check(r.model.pendingPlanningExecutionID==nil &&
              [[[r.model valueForKey:@"routeFailures"] objectForKey:op.actionID] unsignedIntegerValue]==failures,
            @"Duplicate receipt must not create another actual attempt or result window");
        if(unexpected)
        {
            PGOperate *next=Choice(r.model,destination);
            Check([[r.model valueForKey:@"routeExpected"] length]==0 && next.actionID.length>0 &&
                  [[PGElementQuery nodeForOperate:next inNodes:destination.nodes].identifier isEqual:@"unexplored.entry"],
                @"Unknown route result must not permanently ban exploration on the newly observed ordinary page");
            PGExecutionReceipt *nextReceipt=RSPlay(r,next,destination);
            NSNumber *nextStagnant=[r.model valueForKey:@"stagnantAttempts"];
            [r.feedback noteExecution:op result:PGOperateResultSuccess screen:r.detail receipt:receipt];
            Check([r.model.pendingPlanningExecutionID isEqual:nextReceipt.executionID] &&
                  [[r.model valueForKey:@"stagnantAttempts"] isEqual:nextStagnant],
                @"Old duplicate cannot consume the new page's input window or alter its budget");
            RSObserve(r,destination);
            Check(r.model.pendingPlanningExecutionID==nil && [r.model.planningOutcome[@"result"] isEqual:@"unchanged"] &&
                  [[[r.model valueForKey:@"routeFailures"] objectForKey:op.actionID] unsignedIntegerValue]==failures,
                @"Subsequent ordinary exploration must finish without recharging the failed old route");
        }
        return projection;
    } @finally {if(r) RSClose(r);}
}

static NSArray *PGMetamorphicRouteScenarios(void)
{
    NSMutableArray *rows=[NSMutableArray new];
    for(NSNumber *seed in @[@7,@18,@43])
        for(NSString *mutation in @[@"node_order",@"fresh_geometry",@"gesture_entropy",@"duplicate_receipt",
                                    @"unexpected_page",@"unexpected_same_activity",@"unchanged_page",@"late_expected"])
        {
            NSMutableDictionary *row=[@{@"name":[NSString stringWithFormat:@"mr_route_%@_%@",mutation,seed],
                @"relation":mutation,@"seed":seed,@"boundary":@"normalized_planning_execution_feedback",
                @"baseline_valid":@NO,@"mutation_valid":@NO,@"passed":@NO} mutableCopy];
            @try {
                NSDictionary *baseline=MRRouteProjection(@"baseline",seed.unsignedIntegerValue);row[@"baseline"]=baseline;
                Check([baseline[@"result"] isEqual:@"navigation"] && ![baseline[@"route_failed"] boolValue] &&
                      [baseline[@"observations"] unsignedIntegerValue]==2 && [baseline[@"failures"] unsignedIntegerValue]==0 &&
                      ![baseline[@"new_page"] boolValue] && ![baseline[@"new_edge"] boolValue] &&
                      [baseline[@"navigation_novelty"] unsignedIntegerValue]==0,
                    @"Invalid baseline cannot qualify a metamorphic pair");
                row[@"baseline_valid"]=@YES;
                NSDictionary *variant=MRRouteProjection(mutation,seed.unsignedIntegerValue);row[@"variant"]=variant;
                row[@"mutation_valid"]=@YES;
                BOOL failed=[mutation hasPrefix:@"unexpected_"] || [mutation isEqual:@"unchanged_page"];
                Check([variant[@"result"] isEqual:failed ? @"unknown" : @"navigation"] &&
                      [variant[@"route_failed"] boolValue]==failed &&
                      [variant[@"failures"] unsignedIntegerValue]==(failed ? 1 : 0),
                    @"Destination evidence must change the result; harmless perturbations must preserve route confirmation");
                Check(![variant[@"new_page"] boolValue] && ![variant[@"new_edge"] boolValue] &&
                      [variant[@"navigation_novelty"] unsignedIntegerValue]==0 && [variant[@"graph_delta"] unsignedIntegerValue]==0 &&
                      [variant[@"stagnant_before"] isEqual:variant[@"stagnant_after"]],
                    @"Unconfirmed or already-known routes cannot fabricate page novelty or clear no-progress budgets");
                row[@"passed"]=@YES;
            } @catch(NSException *e) {
                row[@"reason"]=e.reason ?: e.name;
                row[@"classification"]=![row[@"baseline_valid"] boolValue] ? @"invalid_baseline" :
                    (![row[@"mutation_valid"] boolValue] ? @"ineligible_mutation" : @"relation_violation");
            }
            [rows addObject:row];
        }
    for(NSNumber *seed in @[@7,@18,@43])
    {
        PGRouteScenario *r=nil;
        @try {
            PGTestUptime=2000+seed.unsignedIntegerValue;r=RSSetup(@"CLICK");
            [r.feedback interrupt];RSObserve(r,r.home);PGOperate *op=Choice(r.model,r.home);
            Check([[r.model valueForKey:@"routeExpected"] length]==0,@"Positive control must be ordinary frontier work");
            RSPlay(r,op,r.home);NSUInteger edges=r.model.graph.transitions.count;
            NSUInteger firstEvent=r.log.rows.count;
            PGStepScreen *next=CoreScreen(@"Generic.NewOrdinaryPage",@[CoreNode(@"new.entry",@"Explore",110)]);
            RSObserve(r,next);[r.feedback finishStep];RSObserve(r,next);
            Check([r.model.planningOutcome[@"result"] isEqual:@"navigation"] &&
                  [r.model.planningOutcome[@"new_page"] boolValue] &&
                  [r.model.planningOutcome[@"new_edge"] boolValue] &&
                  r.model.graph.transitions.count==edges+1 &&
                  [[r.model valueForKey:@"stagnantAttempts"] unsignedIntegerValue]==0,
                @"Ordinary confirmed discovery still earns page/edge novelty and renews the no-progress budget");
            NSUInteger pageNovelty=0;
            for(NSUInteger i=firstEvent;i<r.log.rows.count;i++)
            {
                NSDictionary *event=r.log.rows[i];
                if([event[@"event_type"] isEqual:@"exploration_planning"] &&
                   [event[@"stage"] isEqual:@"novelty"] && [event[@"kind"] isEqual:@"page"]) pageNovelty++;
            }
            Check(pageNovelty==1,@"Confirmed new ordinary page must emit one real page novelty after the input's target reward");
            [rows addObject:@{@"name":[NSString stringWithFormat:@"mr_positive_ordinary_novelty_%@",seed],@"passed":@YES}];
        } @catch(NSException *e) {
            [rows addObject:@{@"name":[NSString stringWithFormat:@"mr_positive_ordinary_novelty_%@",seed],@"passed":@NO,@"reason":e.reason ?: e.name}];
        } @finally {if(r) RSClose(r);}
    }
    return rows;
}
