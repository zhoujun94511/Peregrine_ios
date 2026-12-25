#import "PGActionTiming.h"
#import "PGElementQuery.h"
#import "PGInputReadiness.h"

// Substitute only the host transport clock. Binding, injection, receipt,
// extracted Runner failure branch and Feedback all execute production code.
@interface PGBudgetFeedbackPlayer : PGOperatePlayer
@end
@implementation PGBudgetFeedbackPlayer
+ (PGActionTiming *)actionTiming
{ return [[PGActionTiming alloc] initWithClock:^NSTimeInterval { return PGTestUptime; }]; }
+ (PGInputReadiness *)inputReadiness
{ return [[PGInputReadiness alloc] initWithClock:^NSTimeInterval { return PGTestUptime; }]; }
@end

static NSUInteger BFFCount(PGPreparationLog *log, NSString *type, NSString *key, id value)
{
    NSUInteger count=0;
    for(NSDictionary *row in log.rows)
        if([row[@"event_type"] isEqual:type] && (key==nil || [row[key] isEqual:value])) count++;
    return count;
}
static void BFFObserve(PGExplorationFeedback *f,PGStepScreen *s,PGIdentityApplicationFixture *app,
                       PGExecutionPolicy *policy,PGOverlayGate *gate)
{ Check(BQObserve(f,s,app,policy,gate),@"Fixture must pass the actual ordinary scene gates"); }
static void BFFReady(PGExplorationFeedback *f,PGOperate *op,PGStepScreen *s,PGIdentityApplicationFixture *app,
                     PGExecutionPolicy *policy,PGOverlayGate *gate)
{
    PGTargetReadinessStatus status=[f prepareOperate:op screen:s];
    if([PGTargetReadiness supportsOperate:op])
    {
        Check(status==PGTargetReadinessWait,@"A fresh click must not reuse a failed Ready token");
        [f finishStep];PGTestUptime+=.01;BFFObserve(f,s,app,policy,gate);
        status=[f prepareOperate:op screen:s];
    }
    Check(status==PGTargetReadinessReady,@"A fresh plan must complete its existing preparation path");
}
static PGErrorBindingFixture *BFFLive(PGOperate *op,PGStepScreen *screen)
{
    PGElementNode *source=[PGElementQuery nodeForOperate:op inNodes:screen.nodes];
    Check(source!=nil,@"Transport fixture requires the actual complete source identity");
    PGErrorBindingFixture *live=[PGErrorBindingFixture new];live.exists=YES;live.enabled=YES;
    live.elementType=[source.type isEqual:@"SearchField"] ? XCUIElementTypeSearchField : XCUIElementTypeButton;
    live.identifier=source.identifier;live.label=source.label;
    live.frame=CGRectMake(source.rect.left,source.rect.top,source.rect.width,source.rect.height);return live;
}
static PGExecutionReceipt *BFFPlay(PGExplorationFeedback *f,PGModel *m,PGOperate *op,PGStepScreen *s,
    PGIdentityApplicationFixture *app,PGExecutionPolicy *policy,PGPreparationLog *log,NSInteger timeout,PGOperateResult *result)
{
    PGTestSnapshotNodes=s.nodes;PGExecutionReceipt *receipt=nil;
    *result=[PGBudgetFeedbackPlayer traceOperate:op nodes:s.nodes inApp:app cases:nil log:log timeoutMillis:timeout
        resolveElement:YES screen:s.screenSize policy:policy receipt:&receipt];
    CoreRunnerFailure(m,op,*result,receipt,log);
    [f noteExecution:op result:*result screen:s receipt:receipt];[f finishStep];return receipt;
}

static NSArray *PGBindingBudgetFeedbackScenarios(void)
{
    NSMutableArray *results=[NSMutableArray new];
    for(NSString *mode in @[@"type_budget_backoff",@"type_budget_finite_exit",@"click_budget_fresh_retry",
                            @"type_partial_attempt",@"route_zero_budget",@"route_actual_failure"])
    {
        PGResetTestTransport();NSString *dir=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        PGPreparationLog *log=[[PGPreparationLog alloc] initWithDirectory:dir];log.clock=^NSTimeInterval {return PGTestUptime;};
        NSMutableDictionary *row=[@{@"name":[@"binding_budget_feedback_" stringByAppendingString:mode]} mutableCopy];
        @try {
            PGModel *m=[PGModel new];m.skipRestart=YES;[m setValue:[PGCandidateDeterministicSelector new] forKey:@"selector"];
            PGExplorationFeedback *f=[[PGExplorationFeedback alloc] initWithModel:m log:log clock:log.clock];
            PGExecutionPolicy *policy=[[PGExecutionPolicy alloc] initWithAllowsRestart:NO];
            PGOverlayGate *gate=[PGOverlayGate new];gate.allowsRestart=NO;
            PGIdentityApplicationFixture *app=[PGIdentityApplicationFixture new];app.state=XCUIApplicationStateRunningForeground;
            app.queryFixture=[PGIdentityQueryFixture new];XCUIElement *keyboard=[XCUIElement new];keyboard.exists=YES;
            app.keyboards=[XCUIElementQuery new];app.keyboards.allElementsBoundByIndex=@[keyboard];
            PGElementNode *a=CoreNode(@"library.query",@"Search library",20),*b=CoreNode(@"library.browse",@"Browse",220);
            BOOL route=[mode hasPrefix:@"route_"];
            if(!route && ![mode hasPrefix:@"click_"]) a.type=@"SearchField";
            PGStepScreen *s=CoreScreen(@"Generic.Library",[mode isEqual:@"type_budget_finite_exit"] ? @[a] : @[a,b]);
            PGOperateResult result;PGExecutionReceipt *receipt=nil;PGBlockRecovery *guard=[PGBlockRecovery new];
            BFFObserve(f,s,app,policy,gate);CPBias(m,s,a,b);PGOperate *op=Choice(m,s);

            if(route)
            {
                // Earn both route edges with real receipts and stable next observations.
                BFFReady(f,op,s,app,policy,gate);app.queryFixture.elements=@[BFFLive(op,s)];
                receipt=BFFPlay(f,m,op,s,app,policy,log,8000,&result);
                Check(result==PGOperateResultSuccess && receipt.injectionAttempted,@"Route setup must really attempt its entrance");
                PGElementNode *home=CoreNode(@"return.library",@"Library",20);
                PGStepScreen *detail=CoreScreen(@"Generic.Collection",@[home]);
                BFFObserve(f,detail,app,policy,gate);[f finishStep];BFFObserve(f,detail,app,policy,gate);
                PGOperate *back=Choice(m,detail);BFFReady(f,back,detail,app,policy,gate);
                app.queryFixture.predicate=nil;app.queryFixture.elements=@[BFFLive(back,detail)];
                receipt=BFFPlay(f,m,back,detail,app,policy,log,8000,&result);
                Check(result==PGOperateResultSuccess && receipt.injectionAttempted,@"Return edge requires actual input");
                BFFObserve(f,s,app,policy,gate);[f finishStep];BFFObserve(f,s,app,policy,gate);
                PGState *homeState=[m valueForKey:@"planningGraphState"];
                NSString *branch=[m.planningState actionKeyForNode:b];
                Check([[m.graph unexploredActionIDsForState:homeState] containsObject:branch],@"Real setup must leave Browse unattempted at home");
                // An unattributed outside page change breaks the execution chain,
                // retaining the two confirmed edges and untried home frontier.
                // The tested route below still comes from the real Model choice.
                [f interrupt];
                BFFObserve(f,detail,app,policy,gate);[f finishStep];BFFObserve(f,detail,app,policy,gate);s=detail;
                NSUInteger edges=m.graph.transitions.count;
                Check(edges==2 && [[m.graph unexploredActionIDsForState:homeState] containsObject:branch],
                    @"Unattributed readmission must retain both real edges and the unattempted home branch without fabricating navigation");
                BOOL actual=[mode isEqual:@"route_actual_failure"];
                for(NSUInteger attempt=0;attempt<(actual?1:2);attempt++)
                {
                    op=Choice(m,s);Check([[m valueForKey:@"routeExpected"] length]>0 && [PGElementQuery nodeForOperate:op inNodes:s.nodes]==home,
                        @"The actual Model must choose the learned route to the remaining frontier");
                    BFFReady(f,op,s,app,policy,gate);app.queryFixture.predicate=nil;app.queryFixture.elements=@[BFFLive(op,s)];
                    PGTestQueryMillis=actual ? 0 : 3;PGTestInjectionFailures=actual ? 1 : 0;
                    receipt=BFFPlay(f,m,op,s,app,policy,log,actual?8000:2,&result);PGTestQueryMillis=0;
                    Check(actual ? (result==PGOperateResultExecutionFailed && receipt.injectionAttempted) :
                        (result==PGOperateResultTargetNotFound && !receipt.injectionAttempted && !receipt.bindingRetryable),
                        @"Real route execution must distinguish preparation denial from attempted failure");
                    if(!actual) Check(BFFCount(log,@"target_binding",@"reason",@"preparation_budget_exhausted")==attempt+1,
                        @"Each zero-input route refusal must actually exhaust binding budget");
                    NSUInteger failures=[[[m valueForKey:@"routeFailures"] objectForKey:op.actionID] unsignedIntegerValue];
                    Check(failures==(actual?1:0),@"Zero-injection route denial must not count as an actual navigation failure");
                    Check(m.graph.transitions.count==edges,@"Route failure cannot create another navigation edge");
                    PGTestUptime+=2.1;BFFObserve(f,s,app,policy,gate);
                }
                if(!actual)
                {
                    Check([f recoveryForSignature:@"route" guard:guard allowsRestart:NO]==nil,@"One current preparable candidate retains the existing bounded grace");
                    PGOperate *again=Choice(m,s);
                    Check([[m valueForKey:@"routeExpected"] length]>0 && [again.actionID isEqual:op.actionID],
                        @"Two zero-input denials cannot prune a confirmed route to remaining work");
                }
            }
            else if([mode isEqual:@"type_budget_finite_exit"])
            {
                PGOperate *escape=nil;
                for(NSUInteger attempt=0;attempt<5 && escape==nil;attempt++)
                {
                    BFFReady(f,op,s,app,policy,gate);app.queryFixture.predicate=nil;app.queryFixture.elements=@[BFFLive(op,s)];
                    PGTestQueryMillis=60000;receipt=BFFPlay(f,m,op,s,app,policy,log,8000,&result);PGTestQueryMillis=0;
                    Check(result==PGOperateResultTargetNotFound && !receipt.injectionAttempted && !receipt.bindingRetryable,@"TYPE must return a real budget-denied receipt");
                    Check(BFFCount(log,@"target_binding",@"reason",@"preparation_budget_exhausted")==attempt+1,
                        @"Repeated TYPE refusal must exhaust binding budget rather than miss its source identity");
                    PGTestUptime+=2.1;BFFObserve(f,s,app,policy,gate);
                    escape=[f recoveryForSignature:@"library" guard:guard allowsRestart:NO];
                    if(escape==nil) op=Choice(m,s);
                }
                Check([escape.recoverySource isEqual:@"preparation_budget"] && PGTestTapCount==0 && PGTestTextCount==0,
                    @"Repeated zero-input TYPE budget denials must reach finite preparation exit");
                Check(BFFCount(log,@"preparation_budget",@"stage",@"exhausted")==1 && m.graph.transitions.count==0,
                    @"Preparation exhaustion is one request, never a fabricated input or navigation");
            }
            else
            {
                BOOL partial=[mode isEqual:@"type_partial_attempt"];
                BFFReady(f,op,s,app,policy,gate);PGErrorBindingFixture *stale=BFFLive(op,s);app.queryFixture.elements=@[stale];
                if(partial) PGTestInjectionFailures=1;
                else {stale.knownError=YES;stale.failAfterRead=1;stale.snapshotHook=^{PGTestUptime+=60;};}
                NSString *aid=op.actionID;PGState *origin=[m valueForKey:@"planningGraphState"];
                receipt=BFFPlay(f,m,op,s,app,policy,log,8000,&result);
                Check(partial ? (result==PGOperateResultExecutionFailed && receipt.injectionAttempted && PGTestTapCount==1) :
                    (result==PGOperateResultTargetNotFound && !receipt.injectionAttempted && !receipt.bindingRetryable && PGTestTapCount==0),
                    @"The real receipt, not TYPE result labels, decides whether focus was attempted");
                Check(PGTestTextCount==0 && m.graph.transitions.count==0,@"Rejected or partial input cannot fabricate text delivery or navigation");
                Check([[m.graph unexploredActionIDsForState:origin] containsObject:aid]!=partial,
                    @"Zero-input denial preserves frontier; partial focus consumes its actual attempt");
                Check(BFFCount(log,@"binding_reobserve",nil,nil)==0,@"Budget denial is not the transport retry exemption");
                Check(BFFCount(log,@"action_feedback",@"blacklisted",@YES)==(partial?1:0),@"Only attempted failure may retain the Runner blacklist");
                Check(BFFCount(log,@"preparation_budget",@"reason",@"execution_not_injected")== (partial?0:1),
                    @"A zero-input TYPE budget denial must count once in ordinary preparation memory");
                if(!partial)
                {
                    NSDictionary *binding=nil;for(NSDictionary *event in log.rows) if([event[@"event_type"] isEqual:@"target_binding"]) binding=event;
                    Check([binding[@"reason"] isEqual:@"preparation_budget_exhausted"] && [binding[@"snapshot_reads"] integerValue]==1 &&
                        [binding[@"preparation_elapsed_ms"] integerValue]>=[binding[@"preparation_budget_ms"] integerValue],
                        @"A slow known-error snapshot must terminate on real elapsed budget after exactly one read");
                    Check(BFFCount(log,@"action_timeout",nil,nil)==1,@"A blocked 60-second synchronous read must retain timeout evidence");
                    [f noteExecution:op result:result screen:s receipt:receipt];
                    Check(BFFCount(log,@"preparation_budget",@"reason",@"execution_not_injected")==1,@"Duplicate receipt cannot spend the budget twice");
                    PGTestUptime+=.05;BFFObserve(f,s,app,policy,gate);
                    Check(!m.selector.nodeEligibility(a),@"Rejected source target must cool before expiry");
                    CPBias(m,s,a,b);PGOperate *other=Choice(m,s);
                    Check([PGElementQuery nodeForOperate:other inNodes:s.nodes]==b,@"A different safe candidate must remain selectable during cooldown");
                    [m cancelUninjectedOperate:other];[f finishStep];PGTestUptime+=2.1;BFFObserve(f,s,app,policy,gate);
                    CPBias(m,s,a,b);PGOperate *fresh=Choice(m,s);
                    Check(fresh!=op && [fresh.actionID isEqual:aid],@"Expired cooldown must retain the unexplored target as a fresh plan");
                    BFFReady(f,fresh,s,app,policy,gate);PGErrorBindingFixture *live=BFFLive(fresh,s);
                    NSInteger oldReads=stale.snapshotReads,queries=PGTestQueryCount;app.queryFixture.predicate=nil;app.queryFixture.elements=@[live];
                    receipt=BFFPlay(f,m,fresh,s,app,policy,log,8000,&result);
                    Check(result==PGOperateResultSuccess && receipt.injectionAttempted && live.snapshotReads==2 && stale.snapshotReads==oldReads &&
                        PGTestQueryCount==queries+1 && PGTestTapCount==1,@"Fresh permission must bind a new handle and inject exactly once");
                    Check(PGTestTextCount==([fresh.act isEqual:@"TYPE"]?1:0),@"TYPE retains its actual keyboard readiness and single text injection");
                }
            }
            row[@"passed"]=@YES;
        } @catch(NSException *e) {row[@"passed"]=@NO;row[@"reason"]=e.reason ?: e.name;}
        row[@"events"]=log.rows ?: @[];row[@"queries"]=@(PGTestQueryCount);row[@"focus_attempts"]=@(PGTestTapCount);row[@"text_attempts"]=@(PGTestTextCount);
        [log finish];[[NSFileManager defaultManager] removeItemAtPath:dir error:NULL];[results addObject:row];
    }
    return results;
}
