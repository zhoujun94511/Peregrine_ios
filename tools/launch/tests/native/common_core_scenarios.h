#import "PGObservationTrace.h"
@interface PGModel (PGCommonCoreTestContract)
@property (nonatomic, readonly) id planningState;
@property (nonatomic, readonly) NSDictionary *planningOutcome;
@end

static PGStepScreen *CoreScreen(NSString *activity,NSArray *nodes)
{
    PGStepScreen *s=[PGStepScreen new];s.source=@"snapshot";s.usePoints=YES;s.hierarchyInspected=YES;
    s.activity=activity;s.screenSize=CGSizeMake(390,844);s.pixelSize=s.screenSize;s.nodes=nodes;
    [PGElementNode assignPaths:nodes parentPath:@""];return s;
}
static PGElementNode *CoreNode(NSString *identifier,NSString *label,NSInteger x)
{PGElementNode *n=Node(label,x);n.identifier=identifier;return n;}
static void CoreRunnerFailure(PGModel *model, PGOperate *operate, PGOperateResult result, PGExecutionReceipt *receipt, PGEventLog *events)
{
    BOOL modelClick = YES;
    NSString *signature = @"actual-runner-failure-branch";
#include "runner_model_failure.inc"
}
static PGExecutionReceipt *CoreInject(PGExplorationFeedback *feedback,PGOperate *op,PGStepScreen *screen,PGPreparationLog *log,BOOL bindingFails)
{
    XCUIApplication *app=[XCUIApplication new];app.state=XCUIApplicationStateRunningForeground;
    PGTestElements=@[];
    if(op.queryIdentifier.length || op.queryText.length)
    {
        XCUIElement *live=[XCUIElement new];live.exists=YES;live.enabled=YES;
        live.elementType=[op.name isEqual:@"Image"]?XCUIElementTypeImage:XCUIElementTypeButton;
        live.identifier=op.queryIdentifier ?: @"";live.label=op.queryText ?: @"";live.value=@"";
        live.frame=CGRectMake(op.rect.left+(bindingFails?1000:0),op.rect.top,op.rect.width,op.rect.height);PGTestElements=@[live];
    }
    BOOL injectionFails=PGTestInjectionFailures>0;
    PGTestSnapshotNodes=screen.nodes;PGExecutionReceipt *receipt=nil;
    BOOL allowLifecycle = [op.act.uppercaseString isEqualToString:@"START"];
    PGOperateResult result=[PGOperatePlayer traceOperate:op nodes:screen.nodes inApp:app cases:nil log:log timeoutMillis:8000
        resolveElement:YES screen:screen.screenSize policy:[[PGExecutionPolicy alloc] initWithAllowsRestart:allowLifecycle] receipt:&receipt];
    Check(injectionFails ? (result==PGOperateResultExecutionFailed && receipt.injectionAttempted) : bindingFails ? (result==PGOperateResultTargetNotFound && !receipt.injectionAttempted) :
        (result==PGOperateResultSuccess && receipt.injectionAttempted),@"Only actual Player injection can consume a frontier action");
    CoreRunnerFailure([feedback valueForKey:@"model"], op, result, receipt, log);
    [feedback noteExecution:op result:result screen:screen receipt:receipt];[feedback finishStep];return receipt;
}
static PGExecutionReceipt *CoreAttempt(PGExplorationFeedback *feedback,PGOperate *op,PGStepScreen *screen,PGPreparationLog *log,BOOL bindingFails)
{
    PGTargetReadinessStatus first=[feedback prepareOperate:op screen:screen];
    if([PGTargetReadiness supportsOperate:op])
    {
        Check(first==PGTargetReadinessWait,[NSString stringWithFormat:@"A planned point action must wait on its first observation (status %ld, %@)",(long)first,log.rows.lastObject]);
        [feedback finishStep];Observe(feedback,screen);
        Check([feedback prepareOperate:op screen:screen]==PGTargetReadinessReady,@"Core point action requires a second gate-admitted observation");
    }
    else Check(first==PGTargetReadinessReady,@"Nonpoint construction retains its existing readiness path");
    return CoreInject(feedback,op,screen,log,bindingFails);
}
static PGExecutionReceipt *CoreExecute(PGExplorationFeedback *feedback,PGOperate *op,PGStepScreen *screen,PGPreparationLog *log)
{return CoreAttempt(feedback,op,screen,log,NO);}
static NSArray *PGCommonCoreScenarios(void)
{
    NSMutableArray *results=[NSMutableArray new];
    NSString *path=NSProcessInfo.processInfo.environment[@"PEREGRINE_COMMON_CORE_FIXTURE"];
    NSDictionary *fixture=path ? [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:path] options:0 error:NULL] : nil;
    NSMutableArray *modes=[NSMutableArray arrayWithArray:@[@"choice_is_not_execution",@"navigation_frontier",@"gate_drops_ordinary_edge"]];
#if __has_include("PGExplorationState.h")
    [modes addObjectsFromArray:@[@"failed_binding_retains_frontier",@"failed_binding_retry_budget",@"failed_injection_consumes_attempt",@"late_receipt_unknown",@"duplicate_receipt_once",@"unstable_destination_unknown",@"early_destination_wait",@"route_to_remaining_branch",@"implicit_back_verification_frontier"]];
    [modes addObjectsFromArray:@[@"implicit_back_protected_boundary",@"implicit_back_source_boundary",@"implicit_back_unread_boundary",@"implicit_back_preempted"]];
#endif
    for(NSUInteger i=0;i<5;i++) [modes addObject:[NSString stringWithFormat:@"recorded_dynamic_%lu",(unsigned long)i]];
    [modes addObject:@"recorded_dynamic_sequence"];
    for(NSString *mode in modes)
    {
        PGResetTestTransport();NSString *dir=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        PGPreparationLog *log=[[PGPreparationLog alloc] initWithDirectory:dir];
        @try {
            __block NSTimeInterval now=100;log.clock=^NSTimeInterval{return now;};
            PGModel *model=[PGModel new];model.skipRestart=YES;[model setValue:[PGCandidateDeterministicSelector new] forKey:@"selector"];
            PGExplorationFeedback *feedback=[[PGExplorationFeedback alloc] initWithModel:model log:log clock:^NSTimeInterval{return now;}];
            if([mode hasPrefix:@"recorded_dynamic_"])
            {
                Check(fixture[@"samples"]!=nil,@"Saved real repeated-action inputs must be configured");
                NSUInteger index=[[mode componentsSeparatedByString:@"_"].lastObject integerValue];
                NSDictionary *sample=fixture[@"samples"][index];NSError *error=nil;
                PGStepScreen *before=[PGObservationTrace screenFromFrame:sample[@"before"] error:&error];
                PGStepScreen *after=[PGObservationTrace screenFromFrame:sample[@"after"] error:&error];
                Check(before!=nil && after!=nil && error==nil,@"Recorded before/after frames pass real codec");
                PGElementNode *target=nil;for(PGElementNode *node in before.nodes)
                    if(node.rect.left==21 && node.rect.top==699 && node.rect.width==36 && node.rect.height==52) target=node;
                Check(target!=nil,@"Real repeated anonymous target remains present");
                Observe(feedback,before);CPBias(model,before,target,nil);PGOperate *op=Choice(model,before);
                Check(op.rect.left==target.rect.left && op.rect.top==target.rect.top,@"The first production choice must reproduce the recorded target");
                CoreExecute(feedback,op,before,log);now+=.2;Observe(feedback,after);
                PGElementNode *again=nil;for(PGElementNode *node in after.nodes)
                    if(node.rect.left==21 && node.rect.top==699 && node.rect.width==36 && node.rect.height==52) again=node;
                Check(again!=nil,@"Same target exists after the dynamic update");CPBias(model,after,again,nil);
                PGOperate *next=Choice(model,after);
                Check(![next.actionID isEqual:op.actionID],@"Caption/control-visibility changes must not grant an already attempted target another frontier visit");
                Check([model respondsToSelector:@selector(planningOutcome)] && ![model.planningOutcome[@"result"] isEqual:@"navigation"],
                    @"Raw text/control churn cannot be navigation credit for graph, learning or recovery");
                for(NSDictionary *row in log.rows) if([row[@"event_type"] isEqual:@"exploration_outcome"])
                    Check(![row[@"stage"] isEqual:@"observed_progress"],@"The same shared content-only result must not credit a second legacy progress path");
                if([mode isEqual:@"recorded_dynamic_sequence"])
                {
                    // Observe saved noise repeatedly WITHOUT pretending that a
                    // different selected action caused a historical recording.
                    // No further receipt means no further learned transition.
                    NSUInteger edges=model.graph.transitions.count;
                    for(NSUInteger pass=0;pass<5;pass++) for(NSDictionary *saved in fixture[@"samples"])
                        for(NSString *side in @[@"before",@"after"])
                        {
                            [feedback finishStep];PGStepScreen *screen=[PGObservationTrace screenFromFrame:saved[side] error:&error];
                            Observe(feedback,screen);PGElementNode *same=nil;for(PGElementNode *node in screen.nodes)
                                if(node.rect.left==21 && node.rect.top==699 && node.rect.width==36 && node.rect.height==52) same=node;
                            Check(same!=nil,@"The saved stable target must exist in each noise capture");CPBias(model,screen,same,nil);
                            Check(![Choice(model,screen).actionID isEqual:op.actionID],@"Fifty real saved noise observations must not rearm the original attempted target");
                            Check(model.graph.transitions.count==edges,@"No receipt means no additional edge while observing dynamic history");
                        }
                }
            }
            else
            {
                PGElementNode *a=CoreNode(@"open-first",@"First branch",20),*b=CoreNode(@"open-second",@"Second branch",220);
                PGStepScreen *home=CoreScreen(@"Generic.Host",@[a,b]);Observe(feedback,home);CPBias(model,home,a,b);
                PGOperate *op=Choice(model,home);Check([op.text isEqual:a.label],@"Deterministic first branch must be selected");
                if([mode isEqual:@"failed_binding_retry_budget"])
                {
                    PGBlockRecovery *guard=[PGBlockRecovery new];PGOperate *escape=nil;
                    for(NSUInteger attempt=0;attempt<8 && escape==nil;attempt++)
                    {
                        CoreAttempt(feedback,op,home,log,YES);
                        now+=3;Observe(feedback,home);
                        escape=[feedback recoveryForSignature:@"same-ordinary-page" guard:guard allowsRestart:NO];
                        if(escape==nil) { CPBias(model,home,a,b);op=Choice(model,home); }
                    }
                    Check([escape.act isEqual:@"BACK"] && [escape.recoverySource isEqual:@"preparation_budget"] && PGTestTapCount==0,
                        @"Repeated real Runner/Player no-injection failures must reach the existing finite preparation escape");
                    Check(model.graph.transitions.count==0,@"Rejected binding retries cannot invent navigation");
                    [results addObject:@{@"name":[@"common_core_" stringByAppendingString:mode],@"passed":@YES,@"events":log.rows ?: @[]}];
                    [log finish];[[NSFileManager defaultManager] removeItemAtPath:dir error:NULL];continue;
                }
                if([mode isEqual:@"choice_is_not_execution"])
                {
                    [feedback finishStep];now+=.2;Observe(feedback,home);Choice(model,home);
                    Check(model.graph.transitions.count==0,@"Repeated planning/observing without execution cannot create a learned edge");
                }
                else
                {
                    if([mode isEqual:@"late_receipt_unknown"])
                    {
#if __has_include("PGExplorationState.h")
                        Observe(feedback,CoreScreen(@"Generic.Other",@[CoreNode(@"elsewhere",@"Elsewhere",20)]));
                        [model notePlanningExecution:op succeeded:YES attempted:YES executionID:@"delayed-receipt"];
                        Check(model.graph.transitions.count==0,@"A late receipt cannot bind to a different current source page");
                        Check([log.anomalies fields][@"anomalies"][@"planning_unknown"]!=nil,@"Late association is explicitly unknown");
#endif
                        [results addObject:@{@"name":[@"common_core_" stringByAppendingString:mode],@"passed":@YES,@"events":log.rows ?: @[]}];
                        [log finish];[[NSFileManager defaultManager] removeItemAtPath:dir error:NULL];continue;
                    }
                    if([mode isEqual:@"failed_binding_retains_frontier"] || [mode isEqual:@"failed_injection_consumes_attempt"])
                    {
                        BOOL failedInjection=[mode isEqual:@"failed_injection_consumes_attempt"];
                        if(failedInjection) PGTestInjectionFailures=1;
                        CoreAttempt(feedback,op,home,log,!failedInjection);
                        if(!failedInjection) Check(Visits(model,[model.selector keyForNode:a])==1,
                            @"A no-injection receipt must roll back the selector visit as well as preserving graph frontier");
                        now+=.2;Observe(feedback,home);CPBias(model,home,a,b);
                        PGOperate *alternative=Choice(model,home);
                        BOOL selectsSame=[alternative.actionID isEqual:op.actionID];
                        Check(!selectsSame && model.graph.transitions.count==0,
                            @"Actual injected failure or temporary no-injection backoff must allow the other branch, never a graph edge");
                        if(!failedInjection)
                        {
                            [model cancelUninjectedOperate:alternative]; // The test did not execute this second plan.
                            now+=3;
                            for(NSUInteger i=0;i<8;i++) { [feedback finishStep];Observe(feedback,home); }
                            CPBias(model,home,a,b);
                            Check([Choice(model,home).actionID isEqual:op.actionID] && model.graph.transitions.count==0,
                                @"An actual Runner no-injection rejection must expire without permanently removing the unexplored frontier action");
                        }
                        [results addObject:@{@"name":[@"common_core_" stringByAppendingString:mode],@"passed":@YES,@"events":log.rows ?: @[]}];
                        [log finish];[[NSFileManager defaultManager] removeItemAtPath:dir error:NULL];continue;
                    }
                    PGExecutionReceipt *receipt=CoreExecute(feedback,op,home,log);
#if __has_include("PGExplorationState.h")
                    if([mode isEqual:@"duplicate_receipt_once"])
                        [model notePlanningExecution:op succeeded:YES attempted:YES executionID:receipt.executionID];
#endif
                    if([mode isEqual:@"gate_drops_ordinary_edge"])
                    {
                        PGOverlayDecision *gate=[PGOverlayDecision new];gate.action=PGOverlayActionOperate;gate.outcomeScene=@"paywall";
                        [feedback observeProtectedDecision:gate];
                    }
                    PGStepScreen *detail=CoreScreen(@"Generic.Host",@[CoreNode(@"return-home",@"Back",20)]);
                    now+=.2;Observe(feedback,detail);
                    if([mode isEqual:@"early_destination_wait"])
                    {
                        Check(model.graph.transitions.count==0 && Choice(model,detail).act.length==0,
                            @"One changed capture neither confirms navigation nor permits a competing choice");
                        for(NSDictionary *row in log.rows) if([row[@"event_type"] isEqual:@"exploration_outcome"])
                            Check(![row[@"stage"] isEqual:@"observed_progress"],@"Legacy outcome cannot settle before the shared destination confirmation");
                    }
                    [feedback finishStep];now+=.2;
                    if([mode isEqual:@"unstable_destination_unknown"])
                    {
                        Observe(feedback,CoreScreen(@"Generic.Host",@[CoreNode(@"transient",@"Temporary",20)]));[feedback finishStep];now+=.2;
                        Observe(feedback,CoreScreen(@"Generic.Host",@[CoreNode(@"third",@"Different",20)]));
                        Check([model.planningOutcome[@"result"] isEqual:@"unknown"] && model.graph.transitions.count==0,
                            @"Three different destinations end uncertainty without fabricating an edge or blocking forever");
                        [results addObject:@{@"name":[@"common_core_" stringByAppendingString:mode],@"passed":@YES,@"events":log.rows ?: @[]}];
                        [log finish];[[NSFileManager defaultManager] removeItemAtPath:dir error:NULL];continue;
                    }
                    Observe(feedback,detail);
                    if([mode isEqual:@"gate_drops_ordinary_edge"])
                        Check(model.graph.transitions.count==0,@"An explicit protected observation breaks ordinary graph association");
                    else
                    {
                        Check(model.graph.transitions.count==1,@"Exactly one executed, twice observed navigation creates one confirmed edge");
                        PGOperate *back=Choice(model,detail);CoreExecute(feedback,back,detail,log);
                        if([mode hasPrefix:@"implicit_back_"])
                        {
                            // Consume the detail's sole visual action without
                            // navigation, forcing the model's ordinary BACK.
                            Observe(feedback,detail);[feedback finishStep];Observe(feedback,detail);
                            PGRecoveryProbe *probe=[[PGRecoveryProbe alloc] initWithLog:log];
                            detail.captureStartedAt=now;detail.observationID=NSUUID.UUID.UUIDString;now+=.01;
                            [probe observeScreen:detail decision:nil foreground:YES];
                            back=Choice(model,detail);Check([back.act isEqual:@"BACK"],@"A genuinely exhausted model page requests the existing safe Back");
                            CoreExecute(feedback,back,detail,log);
                            Check(log.recovery.active,@"Actual Back must retain the existing recovery ledger episode");
                            BOOL boundary=![mode isEqual:@"implicit_back_verification_frontier"];
                            if([mode isEqual:@"implicit_back_protected_boundary"])
                            {
                                PGOverlayDecision *gate=[PGOverlayDecision new];gate.action=PGOverlayActionOperate;gate.outcomeScene=@"ad";
                                [feedback observeProtectedDecision:gate];
                            }
                            if([mode isEqual:@"implicit_back_preempted"]) [feedback interrupt];
                            for(NSUInteger i=0;i<4;i++)
                            {
                                home.source=(i==0 && [mode isEqual:@"implicit_back_source_boundary"]) ? @"stub" : @"snapshot";
                                home.hierarchyUnread=i==0 && [mode isEqual:@"implicit_back_unread_boundary"];
                                now+=.2;home.captureStartedAt=now;home.observationID=NSUUID.UUID.UUIDString;now+=.01;
                                [feedback beginStep];[probe observeScreen:home decision:nil foreground:YES];
                                if([probe shouldWaitForVerification]) [feedback holdForRecoveryVerificationWithScreen:home];
                                else [feedback observeScreen:home];
                                [feedback finishStep];
                            }
                            BOOL learned=NO;for(PGTransition *edge in model.graph.transitions)
                                if([edge.actionID isEqual:@"BACK"] && ![edge.from.key isEqual:edge.to.key]) learned=YES;
                            Check(boundary ? !learned : learned,@"Only the same ordinary Back episode may preserve a confirmed return across verification; protected, unread, source and preemption boundaries sever it");
                            if(boundary)
                            {
                                [results addObject:@{@"name":[@"common_core_" stringByAppendingString:mode],@"passed":@YES,@"events":log.rows ?: @[]}];
                                [log finish];[[NSFileManager defaultManager] removeItemAtPath:dir error:NULL];continue;
                            }
                        }
                        now+=.2;Observe(feedback,home);[feedback finishStep];now+=.2;Observe(feedback,home);CPBias(model,home,a,b);
                        PGOperate *next=Choice(model,home);
                        Check([next.text isEqual:b.label],@"Returning to the same shared family selects the untried branch instead of the highest-score attempted entrance");
                        if([mode isEqual:@"route_to_remaining_branch"] || [mode isEqual:@"implicit_back_verification_frontier"])
                        {
                            // Keep an actual untried branch at home, leave via
                            // the existing screen gesture, then use the learned
                            // Back edge from the exhausted detail page.
                            [model discardLatestOperate];model.selector.space=home.screenSize;
                            model.selector.gestures=[[PGGestureMix alloc] initWithRatios:@{@"SWIPE":@1,@"PINCH":@0,@"LONG_PRESS":@0,@"DOUBLE_TAP":@0,@"DRAG":@0}];
                            PGOperate *swipe=Choice(model,home);Check([swipe.act hasPrefix:@"SWIPE"],@"The real selector must construct the screen gesture");
                            XCUIApplication *app=[XCUIApplication new];app.state=XCUIApplicationStateRunningForeground;PGExecutionReceipt *swipeReceipt=nil;
                            PGOperateResult result=[PGOperatePlayer traceOperate:swipe nodes:home.nodes inApp:app cases:nil log:log timeoutMillis:8000 resolveElement:YES
                                screen:home.screenSize policy:[[PGExecutionPolicy alloc] initWithAllowsRestart:NO] receipt:&swipeReceipt];
                            Check(result==PGOperateResultSuccess && swipeReceipt.injectionAttempted,@"Real screen gesture transport must execute");
                            [feedback noteExecution:swipe result:result screen:home receipt:swipeReceipt];[feedback finishStep];
                            model.selector.gestures=nil;Observe(feedback,detail);[feedback finishStep];Observe(feedback,detail);
                            PGOperate *route=Choice(model,detail);Check([mode isEqual:@"implicit_back_verification_frontier"] ? [route.act isEqual:@"BACK"] : [route.text isEqual:@"Back"],@"Exhausted detail routes through its confirmed return edge");
                            BOOL routed=NO;for(NSDictionary *event in log.rows) if([event[@"event_type"] isEqual:@"exploration_planning"] && [event[@"mode"] isEqual:@"route"]) routed=YES;
                            Check(routed,@"The route is a graph decision, not a random recovery Back");
                            CoreExecute(feedback,route,detail,log);Observe(feedback,home);[feedback finishStep];Observe(feedback,home);CPBias(model,home,a,b);
                            Check([Choice(model,home).text isEqual:b.label],@"Route arrival preserves the remaining branch's unattempted budget");
                        }
                    }
                }
            }
            [results addObject:@{@"name":[@"common_core_" stringByAppendingString:mode],@"passed":@YES,@"events":log.rows ?: @[]}];
        } @catch(NSException *e) {[results addObject:@{@"name":[@"common_core_" stringByAppendingString:mode],@"passed":@NO,@"reason":e.reason ?: e.name,@"events":log.rows ?: @[]}];}
        [log finish];[[NSFileManager defaultManager] removeItemAtPath:dir error:NULL];
    }
    return results;
}
