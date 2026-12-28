// Production Model/Selector/Graph and Feedback with synthetic observations.
@interface PGOperateSelector (FLDiscoveryContract)
- (NSSet *)discoveredActionIDsForNodes:(NSArray *)nodes activity:(NSString *)activity;
@end
@interface PGGraph (FLRouteContract)
- (NSArray *)routeToUnexploredStateFrom:(PGState *)state avoidingActionIDs:(NSSet *)avoiding availableFirstActionIDs:(NSSet *)available;
@end
static NSSet *FLDiscovered(PGOperateSelector *selector,NSArray *nodes)
{
    return [selector respondsToSelector:@selector(discoveredActionIDsForNodes:activity:)] ?
        [selector discoveredActionIDsForNodes:nodes activity:@"Generic.Filter"] :
        [selector availableActionIDsForNodes:nodes activity:@"Generic.Filter"];
}
static double FLValue(PGOperateSelector *selector, NSString *key)
{return [[[[selector valueForKey:@"memory"] objectForKey:key] valueForKey:@"value"] doubleValue];}
static PGState *FLState(PGModel *model)
{for(PGState *s in model.graph.states) if([s.key isEqual:model.planningState.pageKey]) return s;return nil;}
static NSArray *PGFrontierLearningScenarios(void)
{
    NSMutableArray *rows=[NSMutableArray new];
    void (^run)(NSString *,void (^)(void))=^(NSString *name,void (^body)(void)) {
        @try {PGResetTestTransport();body();[rows addObject:@{@"name":name,@"passed":@YES}];}
        @catch(NSException *e) {[rows addObject:@{@"name":name,@"passed":@NO,@"reason":e.reason ?: e.name}];}
    };
    run(@"frontier_cooling_branch_survives_departure",^{
        NSString *dir=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        PGPreparationLog *log=[[PGPreparationLog alloc] initWithDirectory:dir];
        @try {
            __block NSTimeInterval now=100;log.clock=^NSTimeInterval{return now;};
            PGModel *model=[PGModel new];model.skipRestart=YES;[model setValue:[PGCandidateDeterministicSelector new] forKey:@"selector"];
            PGExplorationFeedback *f=[[PGExplorationFeedback alloc] initWithModel:model log:log clock:^NSTimeInterval{return now;}];
            PGElementNode *a=CoreNode(@"branch.a",@"Branch A",20),*b=CoreNode(@"branch.b",@"Branch B",220);
            PGStepScreen *home=CoreScreen(@"Generic.Home",@[a,b]);Observe(f,home);CPBias(model,home,a,b);
            PGOperate *first=Choice(model,home);NSString *untried=[first.actionID copy];
            CoreAttempt(f,first,home,log,YES); // Real Player rejects the shifted live binding without injection.
            now+=.2;Observe(f,home);PGState *origin=FLState(model);PGOperate *second=Choice(model,home);
            Check(![second.actionID isEqual:untried],@"The current choice must respect temporary preparation cooldown");
            Check([[model.graph unexploredActionIDsForState:origin] containsObject:untried],
                @"Temporary no-injection cooldown cannot erase an observed untried branch from the graph");
            CoreAttempt(f,second,home,log,NO);
            PGStepScreen *away=CoreScreen(@"Generic.Away",@[CoreNode(@"return",@"Return",40)]);
            for(NSUInteger i=0;i<2;i++) {now+=.2;Observe(f,away);}
            PGState *destination=FLState(model);
            // The return edge is a seeded already-confirmed capability. This
            // tests remote planning, not acquisition of a real navigation edge.
            [model.graph addTransitionFrom:destination actionID:@"BACK" to:origin];
            [model.graph noteAttemptedActionID:@"BACK" inState:destination];
            PGOperate *back=Choice(model,away);
            [model.graph noteAttemptedActionID:back.actionID inState:destination];
            PGOperate *route=Choice(model,away);
            Check([route.act isEqual:@"BACK"],@"The remote frontier has a known safe return route");
            NSArray *path=[model.graph routeToUnexploredStateFrom:destination];
            Check(path.count==1 && [((PGTransition *)path.firstObject).to.key isEqual:origin.key],
                @"A departure while cooling must retain the remote path to remaining work");
            now+=3;Observe(f,home);PGOperate *retry=Choice(model,home);
            Check([retry.actionID isEqual:untried],@"Returning after cooldown selects the still-untried branch");
        } @finally {[log finish];[[NSFileManager defaultManager] removeItemAtPath:dir error:NULL];}
    });
    for(NSString *mode in @[@"cancel_rechoose",@"duplicate_absorb",@"real_next_reward"])
    run([@"learning_once_" stringByAppendingString:mode],^{
        PGOperateSelector *s=[[PGOperateSelector alloc] initWithKind:PGAgentKindNStepQ];s.discount=0;s.learningRate=.5;
        NSArray *a=@[CoreNode(@"a",@"First",20)],*b=@[CoreNode(@"b",@"Second",220)];
        [PGElementNode assignPaths:a parentPath:@""];[PGElementNode assignPaths:b parentPath:@""];
        PGOperate *first=[s operateForNodes:a activity:@"Generic.Learn" reward:0];
        if([mode isEqual:@"duplicate_absorb"])
        {
            [s absorbReward:1];Check(fabs(FLValue(s,first.actionID)-.5)<1e-9,@"One reward updates once");
            [s absorbReward:1];Check(fabs(FLValue(s,first.actionID)-.5)<1e-9,@"No new pending action means no duplicate absorption");return;
        }
        [s operateForNodes:b activity:@"Generic.Learn" reward:1];
        Check(fabs(FLValue(s,first.actionID)-.5)<1e-9,@"The first known execution result updates its Q value once");
        if([mode isEqual:@"cancel_rechoose"])
        {
            for(NSUInteger i=0;i<24;i++)
            {
                [s rollbackLatestUninjectedChoice];[s operateForNodes:b activity:@"Generic.Learn" reward:0];
                Check(fabs(FLValue(s,first.actionID)-.5)<1e-9,@"Cancelling and choosing again cannot consume the previous reward twice");
            }
        }
        else
        {
            [s operateForNodes:a activity:@"Generic.Learn" reward:1];
            Check(fabs(FLValue(s,first.actionID)-.75)<1e-9,@"A new real result still updates the n-step window once");
        }
    });
    run(@"learning_unknown_outcome_is_not_zero_reward",^{
        PGModel *m=[PGModel new];m.skipRestart=YES;m.selector.discount=0;m.selector.learningRate=.5;
        PGElementNode *node=CoreNode(@"a",@"Setting",20);node.type=@"Switch";node.value=@"0";
        PGElementNode *other=CoreNode(@"b",@"Other",220);
        NSArray *nodes=@[node,other];[PGElementNode assignPaths:nodes parentPath:@""];
        [m observePlanningNodes:nodes activity:@"Generic.Unknown"];
        CPBias(m,CoreScreen(@"Generic.Unknown",nodes),node,other);
        PGOperate *op=[m operateForNodes:nodes activity:@"Generic.Unknown"];
        Check(op.rect.left==20,@"The known-valued control is the actual selected action");
        id memory=[[m.selector valueForKey:@"memory"] objectForKey:op.actionID];
        [memory setValue:@1 forKey:@"value"];
        [m notePlanningExecution:op succeeded:YES attempted:YES executionID:@"real.unknown"];
        ((PGElementNode *)nodes.firstObject).value=nil;
        [m observePlanningNodes:nodes activity:@"Generic.Unknown"];
        Check([m.planningOutcome[@"result"] isEqual:@"unknown"],@"The synthetic postcondition is explicitly unknown");
        [m operateForNodes:nodes activity:@"Generic.Unknown"];
        Check(fabs([[memory valueForKey:@"value"] doubleValue]-1)<1e-9,@"Unknown evidence must not train the executed action toward zero");
    });
    for(NSString *boundary in @[@"unknown",@"failed",@"stale"])
    run([NSString stringWithFormat:@"learning_%@_breaks_the_nstep_episode",boundary],^{
        PGModel *m=[PGModel new];m.skipRestart=YES;m.selector.learningRate=.5;m.selector.discount=0;
        PGElementNode *a=CoreNode(@"a",@"First",20),*b=CoreNode(@"b",@"Setting",20);
        b.type=@"Switch";b.value=@"0";
        NSArray *first=@[a],*second=@[b],*third=@[CoreNode(@"c",@"Third",20)],*fourth=@[CoreNode(@"d",@"Fourth",20)];
        for(NSArray *nodes in @[first,second,third,fourth]) [PGElementNode assignPaths:nodes parentPath:@""];
        [m observePlanningNodes:first activity:@"Generic.A"];PGOperate *opA=[m operateForNodes:first activity:@"Generic.A"];
        [m notePlanningExecution:opA succeeded:YES attempted:YES executionID:@"actual.A"];
        for(NSUInteger i=0;i<2;i++) [m observePlanningNodes:second activity:@"Generic.B"];
        PGOperate *opB=[m operateForNodes:second activity:@"Generic.B"];
        Check(fabs(FLValue(m.selector,opA.actionID)-.5)<1e-9,@"The known A navigation is learned once before the unknown gap");
        if([boundary isEqual:@"stale"]) [m observePlanningNodes:third activity:@"Generic.C"];
        [m notePlanningExecution:opB succeeded:![boundary isEqual:@"failed"] attempted:YES executionID:@"actual.B"];
        if([boundary isEqual:@"unknown"])
        {
            b.value=nil;[m observePlanningNodes:second activity:@"Generic.B"];
            Check([m.planningOutcome[@"result"] isEqual:@"unknown"],@"B's postcondition is unknown");
        }
        [m observePlanningNodes:third activity:@"Generic.C"];PGOperate *opC=[m operateForNodes:third activity:@"Generic.C"];
        [m notePlanningExecution:opC succeeded:YES attempted:YES executionID:@"actual.C"];
        for(NSUInteger i=0;i<2;i++) [m observePlanningNodes:fourth activity:@"Generic.D"];
        [m operateForNodes:fourth activity:@"Generic.D"];
        Check(fabs(FLValue(m.selector,opA.actionID)-.5)<1e-9 && fabs(FLValue(m.selector,opC.actionID)-.5)<1e-9,
            @"Later known reward starts a new learning episode instead of crossing an unknown transition");
    });
    run(@"frontier_deferred_here_does_not_block_remote_branch",^{
        PGGraph *g=[PGGraph new];PGState *home=[g stateForKey:@"home" activity:@"Home" created:NULL];
        PGState *west=[g stateForKey:@"west" activity:@"West" created:NULL],*east=[g stateForKey:@"east" activity:@"East" created:NULL];
        [g noteAvailableActionIDs:[NSSet setWithArray:@[@"cooling",@"west",@"east"]] forState:home];
        [g noteAttemptedActionID:@"west" inState:home];[g noteAttemptedActionID:@"east" inState:home];
        for(PGState *s in @[west,east]) [g noteAvailableActionIDs:[NSSet setWithObject:@"untried"] forState:s];
        [g addTransitionFrom:home actionID:@"west" to:west];[g addTransitionFrom:home actionID:@"east" to:east];
        NSSet *executable=[NSSet setWithObject:@"east"];
        NSArray *route=[g respondsToSelector:@selector(routeToUnexploredStateFrom:avoidingActionIDs:availableFirstActionIDs:)] ?
            [g routeToUnexploredStateFrom:home avoidingActionIDs:nil availableFirstActionIDs:executable] :
            [g routeToUnexploredStateFrom:home avoidingActionIDs:nil];
        Check(route.count==1 && [((PGTransition *)route.firstObject).actionID isEqual:@"east"],
            @"A deferred local branch and blocked first edge cannot hide another executable route to remote work");
        Check([[g unexploredActionIDsForState:home] containsObject:@"cooling"],@"Route selection does not erase or attempt the deferred branch");
    });
    for(NSString *mode in @[@"disabled",@"invisible",@"target_filter",@"permanent_blacklist",@"persistent_eligibility",@"removed"])
    run([@"frontier_discovery_preserves_" stringByAppendingString:mode],^{
        PGOperateSelector *s=[PGOperateSelector new];PGElementNode *node=CoreNode(@"present",@"Ordinary",20);
        [PGElementNode assignPaths:@[node] parentPath:@""];NSArray *nodes=@[node];
        Check(FLDiscovered(s,nodes).count==1,@"An ordinary node is initially discoverable");
        if([mode isEqual:@"disabled"]) node.enabled=@NO;
        else if([mode isEqual:@"invisible"]) node.visible=NO;
        else if([mode isEqual:@"target_filter"]) s.target=@"absent";
        else if([mode isEqual:@"permanent_blacklist"]) [s blacklistActionID:[[s availableActionIDsForNodes:nodes activity:@"Generic.Filter"] anyObject]];
        else if([mode isEqual:@"persistent_eligibility"]) s.nodeEligibility=^BOOL(PGElementNode *n){return NO;};
        else nodes=@[];
        Check(FLDiscovered(s,nodes).count==0,@"Structural discovery cannot retain a removed, disabled, filtered or permanently excluded target");
        Check(PGTestTapCount==0,@"Discovery is a pure query, never execution authorization");
    });
    for(NSString *mode in @[@"observations",@"cancelled_choice",@"failed_execution",@"stale_receipt",@"boundary"])
    run([@"learning_preserves_" stringByAppendingString:mode],^{
        PGModel *m=[PGModel new];m.skipRestart=YES;m.selector.learningRate=.5;m.selector.discount=0;
        NSArray *nodes=@[CoreNode(@"a",@"First",20),CoreNode(@"b",@"Second",220)];
        [PGElementNode assignPaths:nodes parentPath:@""];[m observePlanningNodes:nodes activity:@"Generic.Learn"];
        PGOperate *op=[m operateForNodes:nodes activity:@"Generic.Learn"];
        id entry=[[m.selector valueForKey:@"memory"] objectForKey:op.actionID];[entry setValue:@1 forKey:@"value"];
        if([mode isEqual:@"cancelled_choice"]) [m cancelUninjectedOperate:op];
        else if([mode isEqual:@"boundary"]) [m interruptPlanning];
        else if(![mode isEqual:@"observations"])
        {
            if([mode isEqual:@"stale_receipt"]) [m observePlanningNodes:@[CoreNode(@"other",@"Other",20)] activity:@"Generic.Other"];
            [m notePlanningExecution:op succeeded:![mode isEqual:@"failed_execution"] attempted:YES executionID:@"terminal.1"];
        }
        for(NSUInteger i=0;i<6;i++)
        {
            [m observePlanningNodes:nodes activity:@"Generic.Learn"];
            [m operateForNodes:nodes activity:@"Generic.Learn"];
            Check(fabs([[entry valueForKey:@"value"] doubleValue]-1)<1e-9,@"No new known result means no learning from zero or repeated choices");
        }
    });
    return rows;
}
