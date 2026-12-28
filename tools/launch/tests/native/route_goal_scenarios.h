#pragma once
#import <objc/runtime.h>

// Actual Model/Selector/Gates/Readiness/Player/receipts. Observations and
// transport are controlled; arrivals alone are never frontier completion.
static NSDictionary *RGChoiceEvent(PGRouteScenario *r)
{
    for(NSDictionary *e in r.log.rows.reverseObjectEnumerator)
        if([e[@"event_type"] isEqual:@"exploration_planning"] && [e[@"stage"] isEqual:@"choice"]) return e;
    return @{};
}
static PGStepScreen *RGScreen(NSString *activity)
{
    NSMutableArray *nodes=[NSMutableArray new];
    for(NSUInteger i=0;i<3;i++) [nodes addObject:CoreNode([NSString stringWithFormat:@"branch.%lu",(unsigned long)i],@"Ordinary branch",20+100*(NSInteger)i)];
    for(NSUInteger i=0;i<3;i++) {
        PGElementNode *cover=CoreNode(@"",@"",20+100*(NSInteger)i);cover.type=@"Image";cover.enabled=@NO;
        cover.clickable=cover.interactive=YES;[nodes addObject:cover];
    }
    PGElementNode *nav=CoreNode(@"section.toggle",@"Other section",317);nav.rect=(PGElementRect){317,624,66,53};[nodes addObject:nav];
    return CoreScreen(activity,nodes);
}
static void RGArrive(PGRouteScenario *r,PGStepScreen *s)
{RSObserve(r,s);[r.feedback finishStep];RSObserve(r,s);}
static PGRouteScenario *RGSetup(void)
{
    PGRouteScenario *r=PDSetup();r.mix.forcedGesture=@"DOUBLE_TAP";
    r.home=RGScreen(@"Generic.First");r.detail=RGScreen(@"Generic.Second");
    RSObserve(r,r.home);PGOperate *a=Choice(r.model,r.home);RSPlay(r,a,r.home);RGArrive(r,r.detail);
    PGOperate *b=Choice(r.model,r.detail);RSPlay(r,b,r.detail);RGArrive(r,r.home);
    Check(r.model.graph.transitions.count==2,@"Both route edges must be earned by real receipts and two fresh observations");
    return r;
}
static NSUInteger RGDeferrals(PGRouteScenario *r)
{
    NSUInteger n=0;for(NSDictionary *e in r.log.rows)
        if([e[@"stage"] isEqual:@"route_goal"] && [e[@"phase"] isEqual:@"deferred"]) n++;
    return n;
}

// Seed no graph history: even setup attempts use production preparation and
// actual Player receipts. Only the resulting observations are controlled.
static void RGPrimeOtherReady(PGRouteScenario *r,PGStepScreen *screen)
{
    RSObserve(r,screen);
    for(NSUInteger i=0;i<16;i++)
    {
        Choice(r.model,screen); // Refresh structural discovery without inventing an attempt.
        NSSet *ready=[r.model.selector availableActionIDsForNodes:screen.nodes activity:screen.activity];
        NSSet *untried=[r.model.graph unexploredActionIDsForState:FLState(r.model)];
        PGElementNode *chosen=nil;
        for(PGElementNode *n in screen.nodes)
        {
            if(!(n.clickable || n.interactive) || !n.visible || (n.enabled && !n.enabled.boolValue)) continue;
            NSString *key=[r.model.planningState actionKeyForNode:n];
            if(n.rect.left!=317 && [ready containsObject:key] && [untried containsObject:key]) {chosen=n;break;}
        }
        if(chosen==nil) return;
        CPBias(r.model,screen,chosen,nil);
        r.model.selector.target=chosen.identifier.length?chosen.identifier:(chosen.label.length?chosen.label:chosen.type);
        PGOperate *op=Choice(r.model,screen);r.model.selector.target=nil;
        Check([op.actionID isEqual:[r.model.planningState actionKeyForNode:chosen]],@"Original setup must execute the selected current semantic action");
        PDPlay(r,op,screen);RSObserve(r,screen);
    }
    Check(NO,@"Original setup has a finite ready-target count");
}
@interface PGGraph (RGGoalContract)
- (NSArray *)routeToUnexploredStateFrom:(PGState *)state avoidingActionIDs:(NSSet *)avoiding availableFirstActionIDs:(NSSet *)available deferringGoalStateKeys:(NSSet *)deferred;
@end
static NSArray *RGGraphRoute(PGGraph *g,PGState *s,NSSet *deferred)
{
    if([g respondsToSelector:@selector(routeToUnexploredStateFrom:avoidingActionIDs:availableFirstActionIDs:deferringGoalStateKeys:)])
        return [g routeToUnexploredStateFrom:s avoidingActionIDs:nil availableFirstActionIDs:nil deferringGoalStateKeys:deferred];
    return [g routeToUnexploredStateFrom:s];
}

static NSArray *PGRouteGoalScenarios(void)
{
    NSMutableArray *rows=[NSMutableArray new];
    for(NSString *mode in @[@"covered_pingpong",@"queries_do_not_consume",@"zero_input",@"wrong_arrival",@"one_frame",
        @"protected_boundary",@"source_boundary",@"duplicate_receipt",@"fresh_local_frontier",@"new_progress_releases"])
    {
        PGRouteScenario *r=nil;NSMutableDictionary *row=[@{@"name":[@"route_goal_" stringByAppendingString:mode]} mutableCopy];
        @try {
            r=RGSetup();PGOperate *route=Choice(r.model,r.home);
            Check([RGChoiceEvent(r)[@"mode"] isEqual:@"route"] && [RGChoiceEvent(r)[@"route_hops"] unsignedIntegerValue]==1,
                @"The last structural frontier still gets its first bounded route probe");
            if([mode isEqual:@"queries_do_not_consume"])
            {
                for(NSUInteger i=0;i<20;i++) {Choice(r.model,r.home);Check(RGDeferrals(r)==0,@"Queries cannot consume a goal probe or create arrival evidence");}
                route=Choice(r.model,r.home);
            }
            if([mode isEqual:@"zero_input"])
            {
                BFFReady(r.feedback,route,r.home,r.app,r.policy,r.gate);CoreInject(r.feedback,route,r.home,r.log,YES);
                Check(RGDeferrals(r)==0,@"A binding refusal cannot claim arrival or retire a remote goal");
            }
            else if([mode isEqual:@"protected_boundary"] || [mode isEqual:@"source_boundary"])
            {
                RSPlay(r,route,r.home);[r.feedback interrupt];
                if([mode isEqual:@"source_boundary"]) r.detail.source=@"stub";
                RGArrive(r,r.detail);Choice(r.model,r.detail);
                Check(RGDeferrals(r)==0,@"A boundary revokes the pending terminal association without inventing arrival evidence");
            }
            else if([mode isEqual:@"one_frame"])
            {
                RSPlay(r,route,r.home);RSObserve(r,r.detail);Choice(r.model,r.detail);
                Check(RGDeferrals(r)==0 && r.model.pendingPlanningExecutionID.length,@"A single destination frame remains pending and cannot retire a goal");
            }
            else if([mode isEqual:@"wrong_arrival"])
            {
                RSPlay(r,route,r.home);PGStepScreen *other=RGScreen(@"Generic.Unexpected");
                for(NSUInteger i=0;i<3;i++) {RSObserve(r,other);[r.feedback finishStep];}
                Choice(r.model,other);Check(RGDeferrals(r)==0,@"Unexpected stable navigation is not the requested goal arrival");
            }
            else
            {
                PGExecutionReceipt *receipt=RSPlay(r,route,r.home);RGArrive(r,r.detail);
                if([mode isEqual:@"duplicate_receipt"])
                    [r.feedback noteExecution:route result:PGOperateResultSuccess screen:r.home receipt:receipt];
                PGOperate *back=Choice(r.model,r.detail);
                Check(RGDeferrals(r)==1,@"Only a confirmed terminal arrival with no ready frontier temporarily defers that goal once");
                Check([RGChoiceEvent(r)[@"mode"] isEqual:@"route"],@"The other unprobed remote goal retains one opportunity");
                RSPlay(r,back,r.detail);RGArrive(r,r.home);PGOperate *next=Choice(r.model,r.home);
                Check(RGDeferrals(r)==2 && ![RGChoiceEvent(r)[@"mode"] isEqual:@"route"],@"Two pages with only covered untried targets cannot sustain a route pingpong");
                for(PGState *s in r.model.graph.states)
                    Check([r.model.graph unexploredActionIDsForState:s].count==3,@"Deferring a route goal cannot erase, attempt or blacklist covered targets");
                if([mode isEqual:@"fresh_local_frontier"] || [mode isEqual:@"new_progress_releases"])
                {
                    for(NSUInteger i=3;i<6;i++) ((PGElementNode *)r.home.nodes[i]).visible=NO;RSObserve(r,r.home);
                    next=Choice(r.model,r.home);
                    Check([RGChoiceEvent(r)[@"mode"] isEqual:@"frontier"] && next.act.length,@"Fresh local readiness always reopens an honestly untried branch");
                    if([mode isEqual:@"new_progress_releases"])
                    {
                        RSPlay(r,next,r.home);RSObserve(r,r.home);
                        NSDictionary *released=nil;for(NSDictionary *e in r.log.rows) if([e[@"stage"] isEqual:@"route_goal"] && [e[@"phase"] isEqual:@"released"]) released=e;
                        Check(released!=nil,@"Real new-target input reopens the remaining deferred goals for a new progress episode");
                    }
                }
            }
            row[@"passed"]=@YES;
        } @catch(NSException *e) {row[@"passed"]=@NO;row[@"reason"]=e.reason?:e.name;}
        if(r) {row[@"events"]=r.log.rows?:@[];RSClose(r);}[rows addObject:row];
    }
    for(NSString *mode in @[@"legacy_nil_receipt",@"confirmed_then_interrupt",@"deferred_history_boundary",@"old_receipt_after_new_choice",@"saturated_zero_input",@"saturated_real_progress"])
    {
        PGRouteScenario *r=RGSetup();NSMutableDictionary *row=[@{@"name":[@"route_goal_" stringByAppendingString:mode]} mutableCopy];
        @try {
            BOOL saturated=[mode hasPrefix:@"saturated_"];
            // Capacity fixture seeds a full episode history, not 512 claimed
            // device traversals. Reopening and the callback are real calls.
            if(saturated)
            {
                ((PGElementNode *)r.home.nodes[3]).visible=NO;RGArrive(r,r.home);Choice(r.model,r.home);
                NSMutableSet *history=[NSMutableSet setWithObject:r.model.planningState.pageKey];
                for(NSUInteger i=0;i<511;i++) [history addObject:[NSString stringWithFormat:@"previous.goal.%lu",(unsigned long)i]];
                [r.model setValue:history forKey:@"routeDeferredGoals"];
                if(class_getInstanceVariable(PGModel.class,"_routeGoalProbeCount")) [r.model setValue:@512 forKey:@"routeGoalProbeCount"];
            }
            PGOperate *route=Choice(r.model,r.home);PGExecutionReceipt *receipt=nil;
            if(saturated)
            {
                Check([RGChoiceEvent(r)[@"mode"] isEqual:@"frontier"] && [RGChoiceEvent(r)[@"route_goal_probe_saturated"] boolValue],@"A fresh local frontier wins but cannot refund saturated remote credit");
                BFFReady(r.feedback,route,r.home,r.app,r.policy,r.gate);
                CoreInject(r.feedback,route,r.home,r.log,[mode isEqual:@"saturated_zero_input"]);
                RGArrive(r,r.home);Choice(r.model,r.home);
                if([mode isEqual:@"saturated_zero_input"])
                    Check([RGChoiceEvent(r)[@"route_goal_probe_saturated"] boolValue],@"Zero input cannot replenish the full episode credit after local reopening");
                else Check(![RGChoiceEvent(r)[@"route_goal_probe_saturated"] boolValue],@"A new actual target opens a new progress episode");
            }
            else
            {
                if([mode isEqual:@"legacy_nil_receipt"])
                    [r.feedback noteExecution:route result:PGOperateResultSuccess screen:r.home receipt:nil];
                else receipt=RSPlay(r,route,r.home);
                RGArrive(r,r.detail);
                if([mode isEqual:@"confirmed_then_interrupt"]) {[r.feedback interrupt];RGArrive(r,r.detail);}
                PGOperate *back=Choice(r.model,r.detail);
                if([mode isEqual:@"legacy_nil_receipt"] || [mode isEqual:@"confirmed_then_interrupt"])
                    Check(RGDeferrals(r)==0,@"Only an associated actual execution and an uninterrupted confirmed arrival may spend a terminal probe");
                else
                {
                    if([mode isEqual:@"old_receipt_after_new_choice"])
                        [r.feedback noteExecution:route result:PGOperateResultSuccess screen:r.home receipt:receipt];
                    RSPlay(r,back,r.detail);RGArrive(r,r.home);Choice(r.model,r.home);
                    Check(RGDeferrals(r)==2 && ![RGChoiceEvent(r)[@"mode"] isEqual:@"route"],@"An old receipt cannot consume or replace the current route association");
                    if([mode isEqual:@"deferred_history_boundary"])
                    {
                        [r.feedback interrupt];RGArrive(r,r.home);Choice(r.model,r.home);
                        Check(RGDeferrals(r)==2 && ![RGChoiceEvent(r)[@"mode"] isEqual:@"route"],@"An interruption is not novelty and cannot rearm deferred remote goals");
                    }
                }
            }
            row[@"passed"]=@YES;
        } @catch(NSException *e) {row[@"passed"]=@NO;row[@"reason"]=e.reason?:e.name;}
        row[@"events"]=r.log.rows?:@[];[rows addObject:row];RSClose(r);
    }
    for(NSString *mode in @[@"original_continuous_window",@"productive_multihop",@"deferred_goal_is_transit",@"goal_queries_are_pure",@"ghost_frontier_cooldown_survives_target_novelty",@"global_cycle_guard_blocks_multihop_route",@"unreachable_goal_cooldown_after_repeated_misses",@"restart_retains_proven_missed_replay_edges",@"scrollable_container_triggers_pagination_before_revisit",@"saturation_restart_cooldown_escalates_aggressively",@"legal_webview_skips_footer_links",@"horizontal_carousel_triggers_swipe_left"])
    {
        PGRouteScenario *r=PDSetup();NSMutableDictionary *row=[@{@"name":[@"route_goal_" stringByAppendingString:mode]} mutableCopy];
        @try {
            if([mode isEqual:@"original_continuous_window"])
            {
                NSString *path=NSProcessInfo.processInfo.environment[@"PEREGRINE_ROUTE_GOAL_FIXTURE"];
                NSDictionary *fixture=path?[NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:path] options:0 error:NULL]:nil;
                Check([fixture[@"original_frames"] count]==3,@"The original continuous three-frame witness is mandatory");
                PGStepScreen *b=SCScreen(@{@"frame":fixture[@"original_frames"][0]}),*a=SCScreen(@{@"frame":fixture[@"original_frames"][1]}),
                    *returned=SCScreen(@{@"frame":fixture[@"original_frames"][2]});
                // PGTestRun adds this foreground activity after capture_end.
                for(PGStepScreen *s in @[a,b,returned]) s.activity=fixture[@"target_activity"];
                r.mix.forcedGesture=@"DOUBLE_TAP";
                RGPrimeOtherReady(r,b);PGOperate *first=Choice(r.model,b);RSPlay(r,first,b);RGArrive(r,a);
                RGPrimeOtherReady(r,a);PGOperate *second=Choice(r.model,a);RSPlay(r,second,a);RGArrive(r,returned);
                NSUInteger routes=0;
                for(NSUInteger i=0;i<4;i++)
                {
                    PGStepScreen *from=i%2?a:returned,*to=i%2?returned:a;
                    PGOperate *op=Choice(r.model,from);
                    if(![RGChoiceEvent(r)[@"mode"] isEqual:@"route"]) break;
                    Check([op.act isEqual:@"DOUBLE_TAP"] && op.rect.left==317 && op.rect.top==624,@"Original route recipe and target geometry remain unchanged");
                    RSPlay(r,op,from);RGArrive(r,to);routes++;
                }
                Check(routes==2 && RGDeferrals(r)==2 && ![RGChoiceEvent(r)[@"mode"] isEqual:@"route"],@"The original two-page witness must terminate route probing after two confirmed unready goals");
                row[@"actual_route_inputs"]=@(routes);row[@"original_frame_sequences"]=fixture[@"original_frame_sequences"];
            }
            else if([mode isEqual:@"productive_multihop"])
            {
                PGElementNode *ab=CoreNode(@"to.second",@"Next section",20),*bc=CoreNode(@"to.third",@"Next section",20),
                    *ba=CoreNode(@"to.first",@"Previous section",220),*cb=CoreNode(@"return.second",@"Previous section",20),
                    *fresh=CoreNode(@"fresh",@"Unvisited branch",220);
                PGStepScreen *a=CoreScreen(@"Generic.RouteFirst",@[ab]),*b=CoreScreen(@"Generic.RouteSecond",@[bc,ba]),
                    *c=CoreScreen(@"Generic.RouteThird",@[cb,fresh]);
                RSObserve(r,a);RSPlay(r,Choice(r.model,a),a);RGArrive(r,b);
                CPBias(r.model,b,bc,ba);RSPlay(r,Choice(r.model,b),b);RGArrive(r,c);
                CPBias(r.model,c,cb,fresh);RSPlay(r,Choice(r.model,c),c);RGArrive(r,b);
                RSPlay(r,Choice(r.model,b),b);RGArrive(r,a);
                PGOperate *hop=Choice(r.model,a);Check([RGChoiceEvent(r)[@"route_hops"] unsignedIntegerValue]==2,@"Real remote work preserves a two-step known route");
                RSPlay(r,hop,a);RGArrive(r,b);hop=Choice(r.model,b);
                Check(RGDeferrals(r)==0 && [RGChoiceEvent(r)[@"route_hops"] unsignedIntegerValue]==1,@"An intermediate arrival is not an unready terminal goal and distance falls");
                RSPlay(r,hop,b);RGArrive(r,c);PGOperate *work=Choice(r.model,c);
                Check([RGChoiceEvent(r)[@"mode"] isEqual:@"frontier"] && [PGElementQuery nodeForOperate:work inNodes:c.nodes]==fresh,@"The real remaining branch wins on arrival");
                RSPlay(r,work,c);Check(RGDeferrals(r)==0,@"A productive route must end with a real fresh target input");
            }
            else if([mode isEqual:@"deferred_goal_is_transit"] || [mode isEqual:@"goal_queries_are_pure"])
            {
                PGGraph *g=r.model.graph;PGState *a=[g stateForKey:@"a" activity:@"A" created:NULL],*b=[g stateForKey:@"b" activity:@"B" created:NULL],
                    *c=[g stateForKey:@"c" activity:@"C" created:NULL];
                [g noteAvailableActionIDs:[NSSet setWithObject:@"ab"] forState:a];[g noteAttemptedActionID:@"ab" inState:a];
                [g noteAvailableActionIDs:[NSSet setWithArray:@[@"blocked",@"bc"]] forState:b];[g noteAttemptedActionID:@"bc" inState:b];
                [g noteAvailableActionIDs:[NSSet setWithObject:@"fresh"] forState:c];
                PGTransition *ab=[g addTransitionFrom:a actionID:@"ab" to:b],*bc=[g addTransitionFrom:b actionID:@"bc" to:c];
                NSInteger observations=g.observationCount;
                for(NSUInteger i=0;i<([mode isEqual:@"goal_queries_are_pure"]?20:1);i++)
                    Check([RGGraphRoute(g,a,[NSSet setWithObject:@"b"]) isEqual:@[ab,bc]],@"A deferred goal remains a valid intermediate route to another frontier");
                Check([g unexploredActionIDsForState:b].count==1 && g.observationCount==observations && g.transitions.count==2,@"Goal queries cannot create observations, attempts, edges or erase work");
                Check(RGGraphRoute(g,a,[NSSet setWithArray:@[@"b",@"c"]])==nil && [g routeToUnexploredStateFrom:a].count==1,@"Legacy queries retain all structural goals independently of temporary scheduling");
            }
            else if([mode isEqual:@"ghost_frontier_cooldown_survives_target_novelty"])
            {
                RSClose(r);r=RGSetup();
                // 1st arrival at r.detail with 0 ready frontier: strike 1 (normal deferral).
                PGOperate *route1=Choice(r.model,r.home);
                Check([RGChoiceEvent(r)[@"mode"] isEqual:@"route"],@"First probe should route to detail");
                RSPlay(r,route1,r.home);RGArrive(r,r.detail);
                PGOperate *back1=Choice(r.model,r.detail);
                Check(RGDeferrals(r)==1,@"First empty arrival defers detail once");
                RSPlay(r,back1,r.detail);RGArrive(r,r.home);Choice(r.model,r.home);
                // Uncover 1 target on r.home and play it -> target novelty clears _routeDeferredGoals.
                ((PGElementNode *)r.home.nodes[3]).visible=NO;RSObserve(r,r.home);
                PGOperate *fresh1=Choice(r.model,r.home);
                Check([RGChoiceEvent(r)[@"mode"] isEqual:@"frontier"],@"Uncovered home target runs as frontier");
                RSPlay(r,fresh1,r.home);
                ((PGElementNode *)r.home.nodes[3]).visible=YES;RGArrive(r,r.home);
                // 2nd arrival at r.detail with identical available set -> strike 2 -> ghost cooldown (32 steps).
                PGOperate *route2=Choice(r.model,r.home);
                Check([RGChoiceEvent(r)[@"mode"] isEqual:@"route"],[NSString stringWithFormat:@"After 1st strike, target novelty allows one re-verification (got mode=%@ goal=%@)",RGChoiceEvent(r)[@"mode"],RGChoiceEvent(r)[@"route_goal"]]);
                RSPlay(r,route2,r.home);RGArrive(r,r.detail);
                PGOperate *back2=Choice(r.model,r.detail);
                Check([back2.act length]>0,@"Detail still has a valid exit after 2nd empty arrival");
                RSPlay(r,back2,r.detail);RGArrive(r,r.home);
                // Uncover a 2nd target on r.home and play it -> target novelty must NOT re-expose ghost-cooled detail!
                ((PGElementNode *)r.home.nodes[4]).visible=NO;RSObserve(r,r.home);
                PGOperate *fresh2=Choice(r.model,r.home);
                Check([RGChoiceEvent(r)[@"mode"] isEqual:@"frontier"],@"Second uncovered home target runs as frontier");
                RSPlay(r,fresh2,r.home);
                ((PGElementNode *)r.home.nodes[4]).visible=YES;RGArrive(r,r.home);
                Choice(r.model,r.home);
                Check(![RGChoiceEvent(r)[@"mode"] isEqual:@"route"],@"Proven ghost-frontier detail must stay in cooldown after unrelated target novelty");
                // If detail actually uncovers a ready target later, cooldown clears immediately.
                ((PGElementNode *)r.detail.nodes[3]).visible=NO;RGArrive(r,r.detail);
                PGOperate *detailWork=Choice(r.model,r.detail);
                Check([RGChoiceEvent(r)[@"mode"] isEqual:@"frontier"] && detailWork.act.length,@"Genuine ready frontier on detail clears ghost cooldown immediately");
            }
            else if([mode isEqual:@"global_cycle_guard_blocks_multihop_route"])
            {
                PGElementNode *ab=CoreNode(@"to.second",@"Next section",20),*bc=CoreNode(@"to.third",@"Next section",20),
                    *ba=CoreNode(@"to.first",@"Previous section",220),*cb=CoreNode(@"return.second",@"Previous section",20),
                    *fresh=CoreNode(@"fresh",@"Unvisited branch",220);
                PGStepScreen *a=CoreScreen(@"Generic.CycleA",@[ab]),*b=CoreScreen(@"Generic.CycleB",@[bc,ba]),
                    *c=CoreScreen(@"Generic.CycleC",@[cb,fresh]);
                RSObserve(r,a);RSPlay(r,Choice(r.model,a),a);RGArrive(r,b);
                CPBias(r.model,b,bc,ba);PGOperate *bcOp=Choice(r.model,b);
                NSString *bcActionID=bcOp.actionID;
                RSPlay(r,bcOp,b);RGArrive(r,c);
                CPBias(r.model,c,cb,fresh);RSPlay(r,Choice(r.model,c),c);RGArrive(r,b);
                RSPlay(r,Choice(r.model,b),b);RGArrive(r,a);
                // Circuit-break bc in PGNavigationCycleGuard on B while currently standing on A.
                PGNavigationCycleGuard *guard=[r.model valueForKey:@"navigationCycleGuard"];
                Check(guard!=nil && bcActionID.length>0,@"Model must expose navigationCycleGuard and learned bc actionID");
                for(NSUInteger i=0;i<4;i++)
                {
                    [guard recordTransitionFromLoop:@"loopB" toLoop:@"loopC" physicalEdge:bcActionID semanticEdge:@"loopB->loopC|CLICK"];
                    [guard recordTransitionFromLoop:@"loopC" toLoop:@"loopB" physicalEdge:@"cb.back" semanticEdge:@"loopC->loopB|CLICK"];
                }
                Check([guard.blockedPhysicalEdges containsObject:bcActionID],@"Cycle guard must block bcActionID");
                RSObserve(r,a);
                Choice(r.model,a);
                Check(![RGChoiceEvent(r)[@"mode"] isEqual:@"route"],@"Page A must not plan a multi-hop route through a globally cycle-blocked exit on page B");
            }
            else if([mode isEqual:@"unreachable_goal_cooldown_after_repeated_misses"])
            {
                PGElementNode *ab=CoreNode(@"to.b",@"Path B",20),*ad=CoreNode(@"to.d",@"Path D",120),
                    *bc=CoreNode(@"b.to.c",@"Into C",20),*ba=CoreNode(@"b.to.a",@"Back A",220),
                    *dc=CoreNode(@"d.to.c",@"Into C",20),
                    *cb=CoreNode(@"c.to.b",@"Back B",20),*fresh=CoreNode(@"c.fresh",@"Target C",220);
                PGStepScreen *a=CoreScreen(@"Generic.ReachA",@[ab,ad]),
                    *b=CoreScreen(@"Generic.ReachB",@[bc,ba]),
                    *d=CoreScreen(@"Generic.ReachD",@[dc]),
                    *c=CoreScreen(@"Generic.ReachC",@[cb,fresh]),
                    *wrong=CoreScreen(@"Generic.UnexpectedOther",@[CoreNode(@"u.stay",@"Stay",20)]);
                // Learn A->B->C->B->A and A->D->C so C is the ONLY page with an untried frontier (fresh).
                RSObserve(r,a);CPBias(r.model,a,ab,ad);RSPlay(r,Choice(r.model,a),a);RGArrive(r,b);
                CPBias(r.model,b,bc,ba);RSPlay(r,Choice(r.model,b),b);RGArrive(r,c);
                CPBias(r.model,c,cb,fresh);RSPlay(r,Choice(r.model,c),c);RGArrive(r,b);
                RSPlay(r,Choice(r.model,b),b);RGArrive(r,a);
                RSPlay(r,Choice(r.model,a),a);RGArrive(r,d);
                RSPlay(r,Choice(r.model,d),d);RGArrive(r,c);
                // Return to A without clicking fresh, leaving C with 1 untried target.
                RGArrive(r,b);RGArrive(r,a);
                // Route miss #1 toward C: A->B->(miss to wrong).
                PGOperate *hop1=Choice(r.model,a);
                Check([RGChoiceEvent(r)[@"mode"] isEqual:@"route"],@"First attempt should route toward C");
                RSPlay(r,hop1,a);RGArrive(r,b);
                PGOperate *hop2=Choice(r.model,b);
                RSPlay(r,hop2,b);for(NSUInteger i=0;i<3;i++) {RSObserve(r,wrong);[r.feedback finishStep];}
                // Route miss #2 toward C via D: D->(miss to wrong) triggers unreachable_cooldown for C.
                RGArrive(r,d);
                PGOperate *hopD=Choice(r.model,d);
                Check([RGChoiceEvent(r)[@"mode"] isEqual:@"route"],@"Second path from D should still get one try before goal cooldown");
                RSPlay(r,hopD,d);for(NSUInteger i=0;i<3;i++) {RSObserve(r,wrong);[r.feedback finishStep];}
                BOOL sawUnreachable=NO;
                for(NSDictionary *e in r.log.rows)
                    if([e[@"stage"] isEqual:@"route_goal"] && [e[@"phase"] isEqual:@"unreachable_cooldown"]) sawUnreachable=YES;
                Check(sawUnreachable,@"Two route misses toward C must place C into unreachable cooldown");
                RGArrive(r,a);
                Choice(r.model,a);
                Check(![RGChoiceEvent(r)[@"mode"] isEqual:@"route"],@"Unreachable goal C must not be routed to during cooldown");
                // Observing C directly clears unreachable cooldown immediately.
                RGArrive(r,c);
                PGOperate *cWork=Choice(r.model,c);
                Check([RGChoiceEvent(r)[@"mode"] isEqual:@"frontier"] && cWork.act.length,@"Reaching C directly clears unreachable cooldown");
            }
            else if([mode isEqual:@"restart_retains_proven_missed_replay_edges"])
            {
                PGStepScreen *s=CoreScreen(@"Generic.RestartEdge",@[CoreNode(@"btn",@"Go",20)]);
                RSObserve(r,s);
                NSMutableDictionary *missed=[@{@"p1|a1|p2":@2, @"p1|a2|p3":@1} mutableCopy];
                NSMutableOrderedSet *order=[NSMutableOrderedSet orderedSetWithArray:@[@"p1|a1|p2",@"p1|a2|p3"]];
                [r.model setValue:missed forKey:@"missedReplayEdges"];
                [r.model setValue:order forKey:@"missedReplayOrder"];
                PGOperate *restartOp=[PGOperate new];restartOp.act=@"RESTART";restartOp.restartSource=@"exploration_cycle";
                [r.model setValue:restartOp forKey:@"latestOperate"];
                [r.model setValue:restartOp forKey:@"explorationEscape"];
                [r.model notePlanningExecution:restartOp succeeded:YES attempted:YES executionID:@"rst-1" foregroundOwned:YES];
                NSDictionary *after=[r.model valueForKey:@"missedReplayEdges"];
                Check([after[@"p1|a1|p2"] unsignedIntegerValue]==2,@"Proven 2-miss replay edge must survive restart");
                Check(after[@"p1|a2|p3"]==nil,@"Transient 1-miss replay edge clears on restart");
            }
            else if([mode isEqual:@"scrollable_container_triggers_pagination_before_revisit"])
            {
                PGElementNode *sv=CoreNode(@"feed.scroll",@"",0);
                sv.type=@"ScrollView";sv.clickable=NO;sv.interactive=NO;sv.scrollable=YES;
                sv.rect=(PGElementRect){0,80,390,680};
                PGElementNode *b1=CoreNode(@"card.1",@"Item 1",20),*b2=CoreNode(@"card.2",@"Item 2",140),*b3=CoreNode(@"card.3",@"Item 3",260);
                PGStepScreen *s=CoreScreen(@"Generic.ScrollFeed",@[sv,b1,b2,b3]);
                RSObserve(r,s);
                for(NSUInteger i=0;i<3;i++) { RSPlay(r,Choice(r.model,s),s); RSObserve(r,s); }
                PGOperate *pag=Choice(r.model,s);
                Check([RGChoiceEvent(r)[@"mode"] isEqual:@"pagination"] && [pag.act isEqual:@"SWIPE_UP"] && pag.recoverySource.length==0,
                    @"Exhausted ScrollView with >=3 controls must trigger ordinary pagination SWIPE_UP before revisit/BACK");
            }
            else if([mode isEqual:@"saturation_restart_cooldown_escalates_aggressively"])
            {
                PGStepScreen *s=CoreScreen(@"Generic.SatRestart",@[CoreNode(@"btn",@"Go",20)]);
                RSObserve(r,s);
                NSArray<NSNumber *> *expected=@[@8,@20,@48,@96,@160];
                for(NSUInteger i=0;i<expected.count;i++)
                {
                    PGOperate *restartOp=[PGOperate new];restartOp.act=@"RESTART";restartOp.restartSource=@"exploration_cycle";
                    [r.model setValue:restartOp forKey:@"latestOperate"];
                    [r.model setValue:restartOp forKey:@"explorationEscape"];
                    [r.model notePlanningExecution:restartOp succeeded:YES attempted:YES
                        executionID:[NSString stringWithFormat:@"sat-rst-%lu",(unsigned long)i] foregroundOwned:YES];
                    NSUInteger cd=[[r.model valueForKey:@"explorationRestartCooldown"] unsignedIntegerValue];
                    Check(cd==expected[i].unsignedIntegerValue,
                        [NSString stringWithFormat:@"Restart #%lu cooldown must be %@ (got %lu)",(unsigned long)(i+1),expected[i],(unsigned long)cd]);
                }
            }
            else if([mode isEqual:@"legal_webview_skips_footer_links"])
            {
                NSMutableArray *nodes=[NSMutableArray array];
                for(NSUInteger i=0;i<5;i++)
                {
                    PGElementNode *lnk=CoreNode([NSString stringWithFormat:@"eula.link.%lu",(unsigned long)i],
                        [NSString stringWithFormat:@"Store %lu",(unsigned long)i],20+60*(NSInteger)i);
                    lnk.type=@"Link";
                    [nodes addObject:lnk];
                }
                PGStepScreen *legal=CoreScreen(@"Page:Privacy Policy",nodes);
                RSObserve(r,legal);
                Choice(r.model,legal);
                Check(![RGChoiceEvent(r)[@"mode"] isEqual:@"frontier"],@"Legal WebView with >=4 Link nodes must not explore EULA footer links as frontier");
            }
            else if([mode isEqual:@"horizontal_carousel_triggers_swipe_left"])
            {
                PGElementNode *carousel=CoreNode(@"banner.carousel",@"",0);
                carousel.type=@"ScrollView";carousel.clickable=NO;carousel.interactive=NO;carousel.scrollable=YES;
                carousel.rect=(PGElementRect){0,120,390,220};
                PGElementNode *btn=CoreNode(@"card.1",@"Featured",20);
                PGStepScreen *s=CoreScreen(@"Generic.CarouselPage",@[carousel,btn]);
                RSObserve(r,s);
                RSPlay(r,Choice(r.model,s),s);RSObserve(r,s);
                PGOperate *swipe=Choice(r.model,s);
                Check([RGChoiceEvent(r)[@"mode"] isEqual:@"pagination"] && [swipe.act isEqual:@"SWIPE_LEFT"] && swipe.rect.height==220,
                    @"Exhausted page with horizontal carousel must emit rect-targeted SWIPE_LEFT pagination");
            }
            row[@"passed"]=@YES;
        } @catch(NSException *e) {row[@"passed"]=@NO;row[@"reason"]=e.reason?:e.name;}
        row[@"events"]=r.log.rows?:@[];[rows addObject:row];RSClose(r);
    }
    return rows;
}
