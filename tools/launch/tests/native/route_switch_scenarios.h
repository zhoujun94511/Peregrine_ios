#pragma once
#import "PGRouteAction.h"

// The four-node learned topology/attempt history is explicitly seeded. The
// subsequent closed route uses real Choice/Gates/Readiness/Player/receipts and
// two fresh expected observations, not fabricated success callbacks.
static PGStepScreen *SWS(NSString *activity,NSString *first,NSString *second,BOOL covered)
{
    PGElementNode *a=CoreNode(first,@"First branch",20),*b=CoreNode(second,@"Second branch",220);
    PGElementNode *cover=CoreNode(@"",@"",220);cover.type=@"Image";cover.enabled=@NO;
    cover.clickable=cover.interactive=YES;cover.visible=covered;
    PGElementNode *value=CoreNode(@"state.value",@"Current state",100);value.type=@"Switch";
    value.value=@"0";value.enabled=@NO;value.clickable=value.interactive=NO;value.rect=(PGElementRect){100,400,80,44};
    NSMutableArray *nodes=[@[a,b,cover,value] mutableCopy];
    for(NSUInteger i=0;i<6;i++)
    {PGElementNode *anchor=CoreNode([NSString stringWithFormat:@"fixed.%lu",(unsigned long)i],@"Fixed structure",20+(i%3)*100);
        anchor.enabled=@NO;anchor.clickable=anchor.interactive=NO;anchor.rect=(PGElementRect){20+(i%3)*100,650+(i/3)*60,80,44};[nodes addObject:anchor];}
    return CoreScreen(activity,nodes);
}
static PGRouteScenario *SWSetup(PGStepScreen **outC,PGStepScreen **outD,BOOL alternate,BOOL sameAction)
{
    PGRouteScenario *r=PDSetup();r.mix.forcedGesture=@"DOUBLE_TAP";
    r.home=SWS(@"Generic.SwitchA",@"ab",@"ad",YES);r.detail=SWS(@"Generic.SwitchB",@"ba",@"bc",YES);
    PGStepScreen *c=SWS(@"Generic.SwitchC",@"c.work",@"c.other",NO),*d=SWS(@"Generic.SwitchD",@"d.work",@"d.other",NO);
    if(alternate && !sameAction) ((PGElementNode *)r.home.nodes[1]).rect=(PGElementRect){220,500,80,44};
    NSMutableArray *states=[NSMutableArray new],*keys=[NSMutableArray new];
    for(PGStepScreen *s in @[r.home,r.detail,c,d])
    {
        RSObserve(r,s);[states addObject:FLState(r.model)];
        NSSet *found=[r.model.selector discoveredActionIDsForNodes:s.nodes activity:s.activity];
        [r.model.graph noteAvailableActionIDs:found forState:FLState(r.model)];
        [keys addObject:@[[r.model.planningState actionKeyForNode:s.nodes[0]],[r.model.planningState actionKeyForNode:s.nodes[1]]]];
        [r.feedback finishStep];
    }
    PGState *mid=nil;
    if(alternate)
    {
        mid=[r.model.graph stateForKey:@"fixture.alternate" activity:@"Generic.Alternate" created:NULL];
        [r.model.graph noteAvailableActionIDs:[NSSet setWithObject:@"fixture.exit"] forState:mid];
        [r.model.graph noteAttemptedActionID:@"fixture.exit" inState:mid];
        PGTransition *edge=[r.model.graph addTransitionFrom:mid actionID:@"fixture.exit" to:states[2]];
        PGOperate *op=[PGOperate new];op.act=@"DOUBLE_TAP";edge.routeAction=[[PGRouteAction alloc] initWithOperate:op];
        [r.model.graph noteTraversalForTransition:edge confirmed:YES elapsedMilliseconds:30000];
    }
    for(NSArray *spec in @[@[@0,@0,@1],@[@0,@1,@3],@[@1,@0,@0],@[@1,@1,@2]])
    {
        NSUInteger from=[spec[0] unsignedIntegerValue],which=[spec[1] unsignedIntegerValue],to=[spec[2] unsignedIntegerValue];
        PGState *state=states[from];NSString *key=keys[from][(sameAction && from==0 && which==1)?0:which];
        if(sameAction && from==0 && which==1) [r.model.graph noteAttemptedActionID:keys[from][1] inState:state];
        [r.model.graph noteAttemptedActionID:key inState:state];
        PGTransition *edge=[r.model.graph addTransitionFrom:state actionID:key to:(alternate && from==0 && which==1)?mid:states[to]];
        PGOperate *recipe=[PGOperate new];recipe.act=(sameAction && from==0 && which==1)?@"CLICK":@"DOUBLE_TAP";edge.routeAction=[[PGRouteAction alloc] initWithOperate:recipe];
        if(alternate && from==0 && which==1) [r.model.graph noteTraversalForTransition:edge confirmed:YES elapsedMilliseconds:30000];
    }
    RSObserve(r,r.home);if(outC)*outC=c;if(outD)*outD=d;return r;
}
static NSUInteger SWDeferrals(PGRouteScenario *r)
{
    NSUInteger n=0;for(NSDictionary *e in r.log.rows)
        if([e[@"stage"] isEqual:@"route_goal"] && [e[@"reason"] isEqual:@"confirmed_route_cycle"]) n++;
    return n;
}
static PGOperate *SWHop(PGRouteScenario *r,PGStepScreen *from,PGStepScreen *to)
{
    PGOperate *op=Choice(r.model,from);
    Check([RGChoiceEvent(r)[@"mode"] isEqual:@"route"] && [RGChoiceEvent(r)[@"route_hops"] unsignedIntegerValue]==2,
        @"Seeded topology must produce a two-hop remote goal through the other current page");
    RSPlay(r,op,from);RGArrive(r,to);
    Check([r.model.planningOutcome[@"result"] isEqual:@"navigation"] && ![r.model.planningOutcome[@"route_failed"] boolValue],
        @"A closed route requires independent actual input and confirmed expected arrival");return op;
}
static NSArray *PGRouteSwitchScenarios(void)
{
    NSMutableArray *rows=[NSMutableArray new];
    for(NSString *mode in @[@"closed_switch",@"queries",@"duplicate",@"interrupted",@"zero_input",@"one_frame",
        @"unknown_arrival",@"legacy_nil",@"changed_recipe",@"changed_exits",@"fresh_local",@"retained_boundary",
        @"changed_value",@"unknown_value",@"unknown_window",@"unassociated_departure",@"source_boundary",@"protected_boundary",
        @"different_goal",@"same_count_exits",@"productive_after_reopen",@"cancelled_preparation",@"alternate_same_goal",@"alternate_same_action"])
    {
        PGRouteScenario *r=nil;NSMutableDictionary *row=[@{@"name":[@"route_switch_" stringByAppendingString:mode]} mutableCopy];
        @try
        {
            PGStepScreen *c=nil,*d=nil;r=SWSetup(&c,&d,[mode hasPrefix:@"alternate_same_"],[mode isEqual:@"alternate_same_action"]);PGOperate *first=SWHop(r,r.home,r.detail);
            if([r.model respondsToSelector:@selector(closedRouteForIntent:)]) row[@"history_after_first"]=@([[r.model valueForKey:@"routeConfirmedLegs"] count]);
            Check(SWDeferrals(r)==0,@"One confirmed intermediate arrival cannot establish a closed cycle");
            if([mode isEqual:@"interrupted"]) {[r.feedback interrupt];RSObserve(r,r.detail);}
            if([mode isEqual:@"source_boundary"])
            {PGStepScreen *s=CoreScreen(r.detail.activity,r.detail.nodes);s.source=@"stub";RSObserve(r,s);RSObserve(r,r.detail);}
            if([mode isEqual:@"protected_boundary"])
            {PGStepScreen *s=CoreScreen(@"Generic.Paywall",@[CoreNode(@"price",@"Premium $9.99 per month",20)]);Check(!BQObserve(r.feedback,s,r.app,r.policy,r.gate),@"Real protected gate consumes paywall");[r.feedback interrupt];r.gate=[PGOverlayGate new];r.gate.allowsRestart=NO;RSObserve(r,r.detail);}
            if([mode isEqual:@"unknown_window"])
            {((PGElementNode *)r.detail.nodes[3]).value=nil;RSObserve(r,r.detail);((PGElementNode *)r.detail.nodes[3]).value=@"0";RSObserve(r,r.detail);}
            if([mode isEqual:@"unassociated_departure"])
            {RSObserve(r,c);RSObserve(r,r.detail);}
            PGOperate *back=Choice(r.model,r.detail);
            Check([RGChoiceEvent(r)[@"mode"] isEqual:@"route"],@"First different goal is a valid unprobed intent");
            if([mode isEqual:@"cancelled_preparation"])
            {[r.model cancelUninjectedOperate:back];back=Choice(r.model,r.detail);}
            if([mode isEqual:@"zero_input"] || [mode isEqual:@"legacy_nil"])
            {
                if([mode isEqual:@"legacy_nil"])
                {PGExecutionReceipt *actual=PDReceiptOnly(r,back,r.detail);Check(actual.injectionAttempted,@"Legacy test still uses actual Player");}
                [r.model notePlanningExecution:back succeeded:YES attempted:![mode isEqual:@"zero_input"] executionID:nil];
                RGArrive(r,r.home);
            }
            else if([mode isEqual:@"unknown_arrival"])
            {
                RSPlay(r,back,r.detail);for(NSUInteger i=0;i<3;i++){RSObserve(r,r.detail);[r.feedback finishStep];}
                RSObserve(r,r.home);
            }
            else
            {
                PGExecutionReceipt *receipt=RSPlay(r,back,r.detail);
                if([mode isEqual:@"one_frame"])
                {RSObserve(r,r.home);Choice(r.model,r.home);Check(SWDeferrals(r)==0 && r.model.pendingPlanningExecutionID.length,@"One frame cannot close a route cycle");}
                else
                {
                    RGArrive(r,r.home);
                    if([r.model respondsToSelector:@selector(closedRouteForIntent:)]) row[@"history_after_second"]=@([[r.model valueForKey:@"routeConfirmedLegs"] count]);
                    if([mode isEqual:@"duplicate"]) [r.feedback noteExecution:back result:PGOperateResultSuccess screen:r.detail receipt:receipt];
                }
            }
            if([mode isEqual:@"changed_recipe"])
            {
                PGTransition *edge=nil;for(PGTransition *e in r.model.graph.transitions) if([e.actionID isEqual:first.actionID]) edge=e;
                PGOperate *op=[PGOperate new];op.act=@"CLICK";edge.routeAction=[[PGRouteAction alloc] initWithOperate:op];
            }
            if([mode isEqual:@"changed_value"] || [mode isEqual:@"unknown_value"])
            {((PGElementNode *)r.home.nodes[3]).value=[mode isEqual:@"unknown_value"]?nil:@"1";RSObserve(r,r.home);}
            if([mode isEqual:@"different_goal"])
            {
                PGState *cs=nil,*bs=nil;for(PGState *s in r.model.graph.states){if([s.activity isEqual:c.activity])cs=s;if([s.activity isEqual:r.detail.activity])bs=s;}
                PGState *es=[r.model.graph stateForKey:@"fixture.new.goal" activity:@"Generic.SwitchE" created:NULL];
                [r.model.graph noteAvailableActionIDs:[NSSet setWithObject:@"fixture.fresh"] forState:es];
                for(NSString *key in [r.model.graph unexploredActionIDsForState:cs]) [r.model.graph noteAttemptedActionID:key inState:cs];
                PGTransition *old=nil;for(PGTransition *e in r.model.graph.transitions)if(e.from==bs && e.to==cs)old=e;
                PGTransition *edge=[r.model.graph addTransitionFrom:bs actionID:old.actionID to:es];edge.routeAction=old.routeAction;
            }
            if([mode isEqual:@"same_count_exits"])
            {
                PGElementNode *ab=r.home.nodes[0],*ad=r.home.nodes[1],*cover=r.home.nodes[2];
                PGElementRect old=ab.rect;ab.rect=ad.rect;ad.rect=old;(void)cover;RSObserve(r,r.home);
                Check([[r.model.selector availableActionIDsForNodes:r.home.nodes activity:r.home.activity] count]==1,@"Equal counts with different members must remain distinct");
                Check([r.model.planningState actionKeyForNode:ad]!=nil,@"Alternate current exit is identified");
            }
            if([mode isEqual:@"changed_exits"] || [mode isEqual:@"fresh_local"])
            {
                ((PGElementNode *)r.home.nodes[1]).rect=(PGElementRect){220,500,80,44};RSObserve(r,r.home);
                if([mode isEqual:@"fresh_local"])
                {
                    PGElementNode *fresh=CoreNode(@"a.fresh",@"New branch",100);fresh.rect=(PGElementRect){100,500,80,44};
                    r.home=CoreScreen(r.home.activity,[r.home.nodes arrayByAddingObject:fresh]);RSObserve(r,r.home);
                }
            }
            if([mode isEqual:@"queries"])
            {NSInteger taps=PGTestTapCount;for(NSUInteger i=0;i<12;i++) Choice(r.model,r.home);Check(PGTestTapCount==taps,@"Route queries cannot inject");}
            PGOperate *next=Choice(r.model,r.home);
            BOOL closed=[@[@"closed_switch",@"queries",@"duplicate",@"retained_boundary",@"productive_after_reopen"] containsObject:mode];
            if(closed)
            {
                Check(SWDeferrals(r)==1,@"A→B→A with the same next intent must defer the unreachable remote goal before a third injection");
                Check(![RGChoiceEvent(r)[@"mode"] isEqual:@"route"],@"With both current exits blocked the loop must enter the existing exhausted path");
                Check([r.model.graph unexploredActionIDsForState:FLState(r.model)].count==0,@"Deferral cannot fabricate local frontier or attempts");
                if([mode isEqual:@"retained_boundary"])
                {[r.feedback interrupt];RSObserve(r,r.home);Choice(r.model,r.home);Check(SWDeferrals(r)==1 && ![RGChoiceEvent(r)[@"mode"] isEqual:@"route"],@"Interruption cannot recharge already deferred goal evidence");}
            }
            else Check(SWDeferrals(r)==0,@"Incomplete, interrupted or changed intent/context cannot be classified as the same confirmed cycle");
            if([mode isEqual:@"changed_recipe"]) Check([RGChoiceEvent(r)[@"mode"] isEqual:@"route"] && [next.act isEqual:@"CLICK"],@"A distinct learned recipe keeps its opportunity");
            if([mode isEqual:@"fresh_local"])
            {Check([RGChoiceEvent(r)[@"mode"] isEqual:@"frontier"],@"Fresh local work always wins over remote cycle scheduling");RSPlay(r,next,r.home);}
            if([mode isEqual:@"different_goal"]) Check([RGChoiceEvent(r)[@"mode"] isEqual:@"route"] && [next.actionID isEqual:first.actionID],@"The same first hop to a distinct remaining goal must retain its opportunity");
            if([mode hasPrefix:@"alternate_same_"])
            {
                Check([RGChoiceEvent(r)[@"mode"] isEqual:@"route"] && ([mode isEqual:@"alternate_same_action"] ? ([next.actionID isEqual:first.actionID] && [next.act isEqual:@"CLICK"]) : ![next.actionID isEqual:first.actionID]) && SWDeferrals(r)==0,
                    @"A proved looping first hop must yield to an executable alternative toward the same goal");
                RSPlay(r,next,r.home); // Actual alternative input; its remote fixture is graph-only.
            }
            if([mode isEqual:@"productive_after_reopen"])
            {
                Check(SWDeferrals(r)==1,@"First establish actual closed-cycle scheduling evidence");
                NSString *origin=[r.model.planningState.pageKey copy];
                ((PGElementNode *)r.home.nodes[1]).rect=(PGElementRect){220,500,80,44};RSObserve(r,r.home);next=Choice(r.model,r.home);
                Check([r.model.planningState.pageKey isEqual:origin],@"Reopening a named current exit keeps the same page family");
                Check([RGChoiceEvent(r)[@"route_hops"] unsignedIntegerValue]==1,@"Restored current exit reaches a genuinely untried goal");
                RSPlay(r,next,r.home);RGArrive(r,d);PGOperate *work=Choice(r.model,d);
                Check([RGChoiceEvent(r)[@"mode"] isEqual:@"frontier"],@"Goal scheduling does not suppress local work on arrival");RSPlay(r,work,d);
                Check([[r.model valueForKey:@"routeDeferredGoals"] count]==0,@"A real new target resets the no-progress episode");
            }
            Check([[r.model valueForKey:@"routeFailures"] count]<=([mode isEqual:@"unknown_arrival"]?1:0),@"Successful closed navigation is not an edge delivery failure");
            row[@"passed"]=@YES;
        }@catch(NSException *e){row[@"passed"]=@NO;row[@"reason"]=e.reason?:e.name;}
        if(r){row[@"events"]=r.log.rows;RSClose(r);}[rows addObject:row];
    }
    return rows;
}
