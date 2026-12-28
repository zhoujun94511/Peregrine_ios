// Included after route_replay_scenarios.h. Every edge used here was earned by
// actual ordinary Gates/Readiness/Player/receipt/Feedback and stable navigation.
@interface RCOwnershipApplication : PGIdentityApplicationFixture
@property (nonatomic, assign) NSInteger tapsBeforeLoss;
@property (nonatomic, assign) XCUIApplicationState stateAfterInput;
@end
@implementation RCOwnershipApplication
- (XCUIApplicationState)state
{return PGTestTapCount>self.tapsBeforeLoss ? self.stateAfterInput : [super state];}
@end
static NSUInteger RCStat(PGTransition *edge,NSString *name)
{return [edge respondsToSelector:NSSelectorFromString(name)] ? [[edge valueForKey:name] unsignedIntegerValue] : 0;}
static double RCCost(PGTransition *edge)
{return [edge respondsToSelector:@selector(routeCostMilliseconds)] ? [[edge valueForKey:@"routeCostMilliseconds"] doubleValue] : 1000;}
static void RCEarn(PGRouteScenario *r,PGStepScreen *from,PGElementNode *target,PGElementNode *other,PGStepScreen *to,double delay)
{
    RSObserve(r,from);if(other) CPBias(r.model,from,target,other);
    PGOperate *op=Choice(r.model,from);
    Check([[PGElementQuery nodeForOperate:op inNodes:from.nodes].identifier isEqual:target.identifier],@"Earn each path with the intended actual frontier input");
    RSPlay(r,op,from);PGTestUptime+=delay;RSObserve(r,to);[r.feedback finishStep];RSObserve(r,to);
    Check([r.model.planningOutcome[@"result"] isEqual:@"navigation"],@"Each competing edge requires two actual admitted destination observations");
}
static NSArray *PGRouteCostChoiceScenarios(void)
{
    NSMutableArray *rows=[NSMutableArray new];
    for(NSNumber *failure in @[@NO,@YES])
    {
        PGRouteScenario *r=nil;
        NSMutableDictionary *row=[@{@"name":failure.boolValue?@"route_cost_choice_first_failure_switch":@"route_cost_choice_long_fast"} mutableCopy];
        @try
        {
            PGResetTestTransport();r=[PGRouteScenario new];
            r.directory=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
            r.log=[[PGPreparationLog alloc] initWithDirectory:r.directory];r.log.clock=^NSTimeInterval{return PGTestUptime;};
            r.model=[PGModel new];r.model.skipRestart=YES;[r.model setValue:[PGCandidateDeterministicSelector new] forKey:@"selector"];
            r.mix=[[PGRouteGestureFixture alloc] initWithRatios:@{}];r.model.selector.gestures=r.mix;
            r.feedback=[[PGExplorationFeedback alloc] initWithModel:r.model log:r.log clock:r.log.clock];
            r.policy=[[PGExecutionPolicy alloc] initWithAllowsRestart:NO];r.gate=[PGOverlayGate new];r.gate.allowsRestart=NO;
            r.app=[PGIdentityApplicationFixture new];r.app.state=XCUIApplicationStateRunningForeground;r.app.queryFixture=[PGIdentityQueryFixture new];
            PGElementNode *enter=CoreNode(@"collection.enter",@"Collection",20),*fresh=CoreNode(@"library.browse",@"Browse",220);
            PGElementNode *slow=CoreNode(@"library.direct",@"Direct",20),*fast=CoreNode(@"intermediate.open",@"Other route",220);
            PGElementNode *last=CoreNode(@"library.finish",@"Library",20);
            r.home=CoreScreen(@"Generic.Library",@[enter,fresh]);r.detail=CoreScreen(@"Generic.Collection",@[slow,fast]);
            PGStepScreen *middle=CoreScreen(@"Generic.Intermediate",@[last]);
            RCEarn(r,r.home,enter,fresh,r.detail,0);
            RCEarn(r,r.detail,slow,fast,r.home,failure.boolValue?3:12);
            [r.feedback interrupt];
            RCEarn(r,r.detail,fast,slow,middle,0);
            RCEarn(r,middle,last,nil,r.home,0);
            Check(r.model.graph.transitions.count==4,@"All four competing edges must come from real confirmed ordinary inputs");
            [r.feedback interrupt];RSObserve(r,r.detail);
            PGOperate *route=Choice(r.model,r.detail);
            Check([[PGElementQuery nodeForOperate:route inNodes:r.detail.nodes].identifier isEqual:fast.identifier],
                @"Actual Model must prefer two fast earned hops over one slow earned hop");
            NSDictionary *choice=nil;
            for(NSDictionary *e in r.log.rows) if([e[@"event_type"] isEqual:@"exploration_planning"] && [e[@"stage"] isEqual:@"choice"]) choice=e;
            Check([choice[@"mode"] isEqual:@"route"] && [choice[@"route_hops"] unsignedIntegerValue]==2 && [choice[@"route_estimated_ms"] doubleValue]>0,
                @"Model must expose the chosen complete path estimate without granting execution permission");
            row[@"initial_route_hops"]=choice[@"route_hops"];row[@"initial_estimated_ms"]=choice[@"route_estimated_ms"];
            if(failure.boolValue)
            {
                RSPlay(r,route,r.detail);PGTestUptime+=6;
                for(NSUInteger i=0;i<3;i++) {[r.feedback finishStep];RSObserve(r,r.detail);}
                Check([r.model.planningOutcome[@"route_failed"] boolValue],@"A real attempted route exhausts its finite arrival window");
                Check([[[r.model valueForKey:@"routeFailures"] objectForKey:route.actionID] unsignedIntegerValue]==1,
                    @"This is a soft first-failure choice change, not the existing two-failure hard exclusion");
                PGOperate *next=Choice(r.model,r.detail);
                Check([[PGElementQuery nodeForOperate:next inNodes:r.detail.nodes].identifier isEqual:slow.identifier],
                    @"Actual Model must replan to the now cheaper direct path after one failed costly arrival");
                row[@"after_first_failure"]=@"direct";
            }
            Check(r.model.graph.transitions.count==4,@"Ranking and mismatch cannot fabricate edges");
            row[@"passed"]=@YES;
        }
        @catch(NSException *e) {row[@"passed"]=@NO;row[@"reason"]=e.reason ?: e.name;}
        @finally {if(r) RSClose(r);}
        [rows addObject:row];
    }
    return rows;
}
static NSArray *PGRouteCostFeedbackScenarios(void)
{
    NSMutableArray *rows=[NSMutableArray new];
    for(NSString *mode in @[@"confirmed_timing",@"duplicate_receipt",@"mismatch",@"zero_injection",@"attempted_failure",
            @"background_failure",@"unknown_failure",@"source_boundary",@"protected_boundary"])
    {
        PGRouteScenario *r=nil;
        NSMutableDictionary *row=[@{@"name":[@"route_cost_feedback_" stringByAppendingString:mode]} mutableCopy];
        @try
        {
            r=RSSetup(@"CLICK");
            PGOperate *op=Choice(r.model,r.detail);
            PGTransition *edge=nil;
            for(PGTransition *candidate in r.model.graph.transitions)
                if([candidate.from.key isEqual:r.model.planningState.pageKey] && [candidate.actionID isEqual:op.actionID]) edge=candidate;
            Check(edge!=nil && [edge.to.key isEqual:[r.model valueForKey:@"routeExpected"]],@"Use a genuinely earned current route");
            NSUInteger arrived=RCStat(edge,@"confirmedArrivals"),failed=RCStat(edge,@"failedArrivals"),samples=RCStat(edge,@"routeCostSamples");
            double cost=RCCost(edge);
            Check(arrived==1 && samples==1,@"The first actual stable navigation must establish one timing and arrival sample");
            PGExecutionReceipt *receipt=nil;
            if([mode isEqual:@"zero_injection"] || [mode hasSuffix:@"failure"])
            {
                BOOL actual=![mode isEqual:@"zero_injection"];
                BOOL owned=![mode isEqual:@"background_failure"] && ![mode isEqual:@"unknown_failure"];
                BFFReady(r.feedback,op,r.detail,r.app,r.policy,r.gate);
                r.app.queryFixture.predicate=nil;r.app.queryFixture.elements=@[BFFLive(op,r.detail)];
                if(!owned)
                {
                    RCOwnershipApplication *lost=[RCOwnershipApplication new];
                    lost.state=XCUIApplicationStateRunningForeground;lost.queryFixture=r.app.queryFixture;lost.keyboards=r.app.keyboards;
                    lost.tapsBeforeLoss=PGTestTapCount;
                    lost.stateAfterInput=[mode isEqual:@"background_failure"] ? XCUIApplicationStateRunningBackground : XCUIApplicationStateUnknown;
                    r.app=lost;
                }
                PGTestQueryMillis=actual?0:3;PGTestInjectionFailures=actual?1:0;
                PGOperateResult result;
                receipt=BFFPlay(r.feedback,r.model,op,r.detail,r.app,r.policy,r.log,actual?8000:2,&result);
                PGTestQueryMillis=0;
                Check(receipt.injectionAttempted==actual && result==(actual?PGOperateResultExecutionFailed:PGOperateResultTargetNotFound),
                    @"Actual Player distinguishes an attempted exception from zero-input preparation refusal");
                if(!owned) Check(receipt.finalState!=XCUIApplicationStateRunningForeground,@"The real receipt must establish lost/unknown ownership after actual input");
                Check(RCStat(edge,@"confirmedArrivals")==arrived && RCStat(edge,@"failedArrivals")==failed+(actual&&owned?1:0),
                    @"Only the actually attempted route failure reduces reliability");
                if(!actual || !owned) Check(RCStat(edge,@"routeCostSamples")==samples && RCCost(edge)==cost,
                    @"Preparation denial must not pollute traversal timing or reliability");
                if(!owned)
                {
                    Check(BFFCount(r.log,@"exploration_planning",@"execution_id",receipt.executionID)>=1,@"Lost ownership still retains the actual attempt record");
                    Check([[[r.model valueForKey:@"routeFailures"] objectForKey:op.actionID] unsignedIntegerValue]==0,
                        @"An unattributable foreground loss cannot spend the route arrival failure budget");
                }
                [r.feedback noteExecution:op result:result screen:r.detail receipt:receipt];
                Check(RCStat(edge,@"failedArrivals")==failed+(actual&&owned?1:0),@"Duplicate failed feedback cannot double count");
            }
            else
            {
                receipt=RSPlay(r,op,r.detail);
                Check(RCStat(edge,@"confirmedArrivals")==arrived && RCStat(edge,@"routeCostSamples")==samples,
                    @"A command return is not confirmed arrival and cannot supply a timing sample yet");
                PGTestUptime+=12;
                if([mode isEqual:@"protected_boundary"])
                {
                    PGStepScreen *paywall=CoreScreen(@"Generic.Paywall",@[CoreNode(@"subscription.buy",@"Subscribe",20)]);
                    Check(!BQObserve(r.feedback,paywall,r.app,r.policy,r.gate),@"Actual protected Gate consumes the observation");
                    Check(r.model.pendingPlanningExecutionID==nil,@"Protected observations invalidate pending association");
                }
                else if([mode isEqual:@"source_boundary"])
                {
                    PGStepScreen *other=CoreScreen(@"Generic.Collection",r.detail.nodes);other.source=@"stub";
                    RSObserve(r,other);
                    Check(r.model.pendingPlanningExecutionID==nil,@"Source change clears pending route authority");
                }
                else if([mode isEqual:@"mismatch"])
                {
                    for(NSUInteger i=0;i<3;i++) {[r.feedback finishStep];RSObserve(r,r.detail);}
                    Check([r.model.planningOutcome[@"result"] isEqual:@"unknown"] && [r.model.planningOutcome[@"route_failed"] boolValue],
                        @"The finite actual route mismatch remains unknown without a fabricated edge");
                    Check(RCStat(edge,@"failedArrivals")==failed+1 && RCStat(edge,@"confirmedArrivals")==arrived,
                        @"Three observations describe one actual failed arrival");
                    Check(RCCost(edge)>cost,@"A real failed arrival must lower this route's relative priority");
                }
                else
                {
                    RSObserve(r,r.home);
                    Check(RCStat(edge,@"confirmedArrivals")==arrived && RCStat(edge,@"routeCostSamples")==samples,
                        @"One destination frame cannot train cost or successful arrival");
                    [r.feedback finishStep];RSObserve(r,r.home);
                    Check([r.model.planningOutcome[@"result"] isEqual:@"navigation"] &&
                        RCStat(edge,@"confirmedArrivals")==arrived+1 && RCStat(edge,@"routeCostSamples")==samples+1 && RCCost(edge)>cost,
                        @"Stable arrival trains one selection-to-confirmation cost including the controlled wait");
                    if([mode isEqual:@"duplicate_receipt"])
                    {
                        double learned=RCCost(edge);
                        [r.feedback noteExecution:op result:PGOperateResultSuccess screen:r.detail receipt:receipt];
                        [r.feedback finishStep];RSObserve(r,r.home);
                        Check(RCCost(edge)==learned && RCStat(edge,@"confirmedArrivals")==arrived+1 &&
                            RCStat(edge,@"routeCostSamples")==samples+1,@"Duplicate/late receipts and repeated frames cannot train a second sample");
                    }
                }
                if([mode hasSuffix:@"boundary"])
                    Check(RCStat(edge,@"confirmedArrivals")==arrived && RCStat(edge,@"failedArrivals")==failed && RCStat(edge,@"routeCostSamples")==samples,
                        @"Interrupted association is neither a navigation success nor an attributable route failure");
            }
            Check(r.model.graph.transitions.count==2,@"Cost learning cannot invent a navigation edge");
            row[@"cost_before_ms"]=@(cost);row[@"cost_after_ms"]=@(RCCost(edge));
            row[@"confirmed_arrivals"]=@(RCStat(edge,@"confirmedArrivals"));row[@"failed_arrivals"]=@(RCStat(edge,@"failedArrivals"));
            row[@"passed"]=@YES;
        }
        @catch(NSException *e) {row[@"passed"]=@NO;row[@"reason"]=e.reason ?: e.name;}
        @finally {PGTestQueryMillis=0;PGTestInjectionFailures=0;if(r) RSClose(r);}
        [rows addObject:row];
    }
    return rows;
}
