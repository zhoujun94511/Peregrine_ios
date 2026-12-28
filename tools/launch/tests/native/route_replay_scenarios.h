// Full ordinary path: real Model/Selector/Gates/Readiness/Player/receipts and
// Feedback. Only observations, transport and gesture entropy are fixtures.
@interface PGRouteGestureFixture : PGGestureMix
@property NSString *forcedGesture;
@property NSString *forcedScroll;
@end
@implementation PGRouteGestureFixture
- (NSString *)nextGesture {return self.forcedGesture ?: @"CLICK";}
- (NSString *)scrollAct {return self.forcedScroll ?: @"SWIPE_UP";}
@end

@interface PGRouteScenario : NSObject
@property PGModel *model;
@property PGExplorationFeedback *feedback;
@property PGPreparationLog *log;
@property PGIdentityApplicationFixture *app;
@property PGExecutionPolicy *policy;
@property PGOverlayGate *gate;
@property PGStepScreen *home;
@property PGStepScreen *detail;
@property PGRouteGestureFixture *mix;
@property PGOperate *learned;
@property NSString *learnedAct;
@property NSString *learnedText;
@property NSString *directory;
@end
@implementation PGRouteScenario
@end
static void RSObserve(PGRouteScenario *r,PGStepScreen *s)
{PGTestUptime+=.2;BFFObserve(r.feedback,s,r.app,r.policy,r.gate);}
static PGExecutionReceipt *RSPlay(PGRouteScenario *r,PGOperate *op,PGStepScreen *s)
{
    BFFReady(r.feedback,op,s,r.app,r.policy,r.gate);
    r.app.queryFixture.predicate=nil;r.app.queryFixture.elements=@[BFFLive(op,s)];
    PGOperateResult result;PGExecutionReceipt *receipt=BFFPlay(r.feedback,r.model,op,s,r.app,r.policy,r.log,8000,&result);
    Check(result==PGOperateResultSuccess && receipt.injectionAttempted,@"Setup and route must execute real production input");
    return receipt;
}
static PGRouteScenario *RSSetupPlus(NSString *act,BOOL alternative)
{
    PGResetTestTransport();PGRouteScenario *r=[PGRouteScenario new];
    r.directory=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    r.log=[[PGPreparationLog alloc] initWithDirectory:r.directory];r.log.clock=^NSTimeInterval{return PGTestUptime;};
    r.model=[PGModel new];r.model.skipRestart=YES;[r.model setValue:[PGCandidateDeterministicSelector new] forKey:@"selector"];
    r.mix=[[PGRouteGestureFixture alloc] initWithRatios:@{}];r.model.selector.gestures=r.mix;
    r.feedback=[[PGExplorationFeedback alloc] initWithModel:r.model log:r.log clock:r.log.clock];
    r.policy=[[PGExecutionPolicy alloc] initWithAllowsRestart:NO];r.gate=[PGOverlayGate new];r.gate.allowsRestart=NO;
    r.app=[PGIdentityApplicationFixture new];r.app.state=XCUIApplicationStateRunningForeground;
    r.app.queryFixture=[PGIdentityQueryFixture new];XCUIElement *keyboard=[XCUIElement new];keyboard.exists=YES;
    r.app.keyboards=[XCUIElementQuery new];r.app.keyboards.allElementsBoundByIndex=@[keyboard];
    PGElementNode *a=CoreNode(@"collection.enter",@"Collection",20),*b=CoreNode(@"library.browse",@"Browse",220);
    r.home=CoreScreen(@"Generic.Library",@[a,b]);RSObserve(r,r.home);CPBias(r.model,r.home,a,b);
    RSPlay(r,Choice(r.model,r.home),r.home);
    PGElementNode *back=CoreNode(@"library.return",@"Library",20);
    if([act isEqual:@"TYPE"]) back.type=@"SearchField";
    if([act isEqual:@"SWIPE_DOWN"]) {back.scrollable=YES;r.mix.forcedScroll=act;}
    PGElementNode *other=CoreNode(@"detail.other",@"Other",220);
    r.detail=CoreScreen(@"Generic.Collection",alternative?@[back,other]:@[back]);
    RSObserve(r,r.detail);[r.feedback finishStep];RSObserve(r,r.detail);
    if(alternative)
    {
        CPBias(r.model,r.detail,other,back);RSPlay(r,Choice(r.model,r.detail),r.detail);
        RSObserve(r,r.detail);CPBias(r.model,r.detail,back,other);
    }
    r.mix.forcedGesture=[@[@"TYPE",@"SWIPE_DOWN"] containsObject:act] ? @"CLICK" : act;
    r.model.selector.inputTexts=@[@"recorded query"];
    r.learned=Choice(r.model,r.detail);r.learnedAct=[r.learned.act copy];r.learnedText=[r.learned.text copy];
    Check([r.learnedAct isEqual:act],@"Setup must earn the specified operation, not seed a graph edge");
    RSPlay(r,r.learned,r.detail);
    // Mutating the returned operation cannot mutate the receipt's frozen recipe.
    r.learned.act=@"PINCH";r.learned.text=@"changed after receipt";
    RSObserve(r,r.home);[r.feedback finishStep];RSObserve(r,r.home);
    Check(r.model.graph.transitions.count==2 && [r.model.graph unexploredActionIDsForState:FLState(r.model)].count==1,
        @"Two actual stable navigation edges must retain an untried home frontier");
    [r.feedback interrupt];RSObserve(r,r.detail);[r.feedback finishStep];RSObserve(r,r.detail);
    return r;
}
static PGRouteScenario *RSSetup(NSString *act) {return RSSetupPlus(act,NO);}
static void RSClose(PGRouteScenario *r)
{[r.log finish];[[NSFileManager defaultManager] removeItemAtPath:r.directory error:NULL];}
static NSArray *PGRouteReplayScenarios(void)
{
    NSMutableArray *rows=[NSMutableArray new];
    for(NSArray *pair in @[@[@"CLICK",@"DOUBLE_TAP"],@[@"CLICK",@"SWIPE"],@[@"DOUBLE_TAP",@"LONG_PRESS"],
        @[@"LONG_PRESS",@"PINCH"],@[@"TYPE",@"DOUBLE_TAP"],@[@"SWIPE_DOWN",@"LONG_PRESS"],@[@"DRAG",@"CLICK"]])
    {
        PGRouteScenario *r=nil;NSString *name=[NSString stringWithFormat:@"route_recipe_%@_ignores_%@",pair[0],pair[1]];
        @try {
            r=RSSetup(pair[0]);r.mix.forcedGesture=pair[1];r.mix.forcedScroll=@"SWIPE_UP";
            r.model.selector.inputTexts=@[@"different query"];
            PGOperate *op=Choice(r.model,r.detail);
            if([pair[0] isEqual:@"DRAG"])
                Check([[r.model valueForKey:@"routeExpected"] length]==0 && r.model.graph.transitions.count==2,
                    @"Unreconstructable drag remains evidence but cannot claim an executable route");
            else
            {
                Check([[r.model valueForKey:@"routeExpected"] length]>0 && [op.act isEqual:r.learnedAct],
                    @"A confirmed route must repeat its earned operation, never a fresh random gesture");
                if([op.act isEqual:@"TYPE"]) Check([op.text isEqual:r.learnedText],@"TYPE route retains its proven input content");
                Check([PGElementQuery nodeForOperate:op inNodes:r.detail.nodes]!=nil && op.path==nil,
                    @"Route must reconstruct the current target and cannot retain an old path");
                RSPlay(r,op,r.detail);
                RSObserve(r,r.home);[r.feedback finishStep];RSObserve(r,r.home);
                Check([r.model.planningOutcome[@"result"] isEqual:@"navigation"] &&
                      ![r.model.planningOutcome[@"route_failed"] boolValue],@"Actual route input still needs stable target-page evidence");
            }
            [rows addObject:@{@"name":name,@"passed":@YES}];
        } @catch(NSException *e) {[rows addObject:@{@"name":name,@"passed":@NO,@"reason":e.reason ?: e.name}];}
        @finally {if(r) RSClose(r);}
    }
    for(NSString *mode in @[@"delayed_expected",@"unchanged_bound",@"wrong_page_bound",@"unstable_bound",
                            @"protected_boundary",@"unknown_boundary",@"source_boundary",@"ordinary_fast",@"late_unstable_expected"])
    {
        PGRouteScenario *r=nil;
        @try {
            r=RSSetup(@"CLICK");r.mix.forcedGesture=@"CLICK";PGOperate *op=Choice(r.model,r.detail);
            PGExecutionReceipt *receipt=RSPlay(r,op,r.detail);NSUInteger edges=r.model.graph.transitions.count;
            if([mode isEqual:@"ordinary_fast"])
            {
                [r.feedback interrupt];RSObserve(r,r.home);op=Choice(r.model,r.home);
                Check([[r.model valueForKey:@"routeExpected"] length]==0,@"The untried home branch is ordinary frontier work");
                RSPlay(r,op,r.home);RSObserve(r,r.home);
                Check(r.model.pendingPlanningExecutionID==nil && [r.model.planningOutcome[@"result"] isEqual:@"unchanged"],
                    @"Non-route unchanged actions keep their original fast postcondition");
            }
            else
            {
                PGStepScreen *first=[mode isEqual:@"wrong_page_bound"] ?
                    CoreScreen(@"Generic.Other",@[CoreNode(@"other",@"Other",90)]) : r.detail;
                RSObserve(r,first);
                Check([r.model.pendingPlanningExecutionID isEqual:receipt.executionID] &&
                      [r.model.planningOutcome[@"result"] isEqual:@"awaiting_observation"],
                    @"One unexpected post-input frame must not immediately fail a learned route");
                PGOperate *waiting=Choice(r.model,first);Check(waiting.act.length==0,@"Awaiting route evidence cannot select another input");
                Check([r.feedback prepareOperate:waiting screen:first]==PGTargetReadinessReady,@"Runner can complete its empty observation step");
                [r.feedback finishStep];
                // Duplicate receipt does not renew or consume the observation window.
                [r.feedback noteExecution:op result:PGOperateResultSuccess screen:r.detail receipt:receipt];
                if([mode isEqual:@"protected_boundary"])
                {
                    PGStepScreen *paywall=CoreScreen(@"Generic.Paywall",@[CoreNode(@"price",@"Premium $9.99 per month",20)]);
                    Check(!BQObserve(r.feedback,paywall,r.app,r.policy,r.gate),@"Actual protected gate must consume the paywall");
                    Check(r.model.pendingPlanningExecutionID==nil && r.model.graph.transitions.count==edges,
                        @"Protected boundary cancels the old route without inventing navigation");
                }
                else if([mode isEqual:@"unknown_boundary"] || [mode isEqual:@"source_boundary"])
                {
                    PGStepScreen *s=CoreScreen(@"Generic.Collection",r.detail.nodes);
                    if([mode isEqual:@"unknown_boundary"]) {s.usePoints=NO;s.hierarchyInspected=NO;s.nodes=@[];}
                    else s.source=@"stub";
                    if([mode isEqual:@"unknown_boundary"])
                        Check(!BQObserve(r.feedback,s,r.app,r.policy,r.gate),@"Unreadable semantic evidence remains held by the actual gates");
                    else RSObserve(r,s);
                    Check(r.model.pendingPlanningExecutionID==nil && r.model.graph.transitions.count==edges,
                        @"Unknown or changed source cannot keep old route authority");
                }
                else
                {
                    for(NSUInteger i=0;i<2;i++)
                    {
                        PGStepScreen *next=[mode isEqual:@"late_unstable_expected"] ? (i==0?r.detail:r.home) :
                            ([mode isEqual:@"delayed_expected"] ? r.home :
                            ([mode isEqual:@"unstable_bound"] ? (i==0?r.home:r.detail) : first));
                        [r.feedback finishStep];RSObserve(r,next);
                        if(i==0) Check(r.model.pendingPlanningExecutionID.length>0 && Choice(r.model,next).act.length==0,
                            @"Route remains input-free until target is stable or the finite observation cap is reached");
                    }
                    Check(r.model.pendingPlanningExecutionID==nil,@"Three post-input observations must finish the finite window");
                    BOOL arrived=[mode isEqual:@"delayed_expected"];
                    Check([r.model.planningOutcome[@"result"] isEqual:arrived?@"navigation":@"unknown"] &&
                          [r.model.planningOutcome[@"route_failed"] boolValue]!=arrived,
                        @"Stable expected arrival succeeds; bounded mismatches remain unknown failures");
                    Check([[[r.model valueForKey:@"routeFailures"] objectForKey:op.actionID] unsignedIntegerValue]==(arrived?0:1),
                        @"One actual route input produces at most one route failure");
                    Check(r.model.graph.transitions.count==edges,@"No wrong or unstable page can add a new route edge");
                }
            }
            [rows addObject:@{@"name":[@"route_observation_" stringByAppendingString:mode],@"passed":@YES}];
        } @catch(NSException *e) {[rows addObject:@{@"name":[@"route_observation_" stringByAppendingString:mode],@"passed":@NO,@"reason":e.reason ?: e.name}];}
        @finally {if(r) RSClose(r);}
    }
    for(NSString *mode in @[@"preference_cannot_replace_route",@"fresh_geometry",@"frontier_randomness"])
    {
        PGRouteScenario *r=nil;
        @try {
            BOOL preference=[mode isEqual:@"preference_cannot_replace_route"];
            r=RSSetupPlus(preference?@"DOUBLE_TAP":@"CLICK",preference);
            if([mode isEqual:@"preference_cannot_replace_route"])
            {
                r.model.selector.preparationContextAvailable=^BOOL{return YES;};
                r.model.selector.nodePreparationRejection=^NSString *(PGElementNode *node,NSString *act) {
                    // Availability previews primary CLICK; replay must check
                    // its actual DOUBLE_TAP kind without substituting a node.
                    return [node.identifier isEqual:@"library.return"] && [act isEqual:@"DOUBLE_TAP"] ? @"preview_rejected" : nil;
                };
                PGOperate *op=Choice(r.model,r.detail);
                Check([op.act isEqual:@"DOUBLE_TAP"] && [[PGElementQuery nodeForOperate:op inNodes:r.detail.nodes].identifier isEqual:@"library.return"],
                    [NSString stringWithFormat:@"An already-attempted unrelated candidate cannot replace the requested route during soft preference (actual %@)",op.act]);
            }
            else if([mode isEqual:@"fresh_geometry"])
            {
                PGElementNode *node=r.detail.nodes.firstObject;node.rect=(PGElementRect){24,200,80,44};
                RSObserve(r,r.detail);r.mix.forcedGesture=@"DOUBLE_TAP";
                PGOperate *op=Choice(r.model,r.detail);
                Check([op.act isEqual:@"CLICK"] && op.rect.left==24,@"Route uses the latest target geometry while retaining learned semantics");
                RSPlay(r,op,r.detail);
            }
            else
            {
                [r.feedback interrupt];RSObserve(r,r.home);r.mix.forcedGesture=@"SWIPE";
                PGOperate *op=Choice(r.model,r.home);
                Check([op.act hasPrefix:@"SWIPE"] && [[r.model valueForKey:@"routeExpected"] length]==0,
                    @"Ordinary frontier exploration keeps its configured gesture diversity");
            }
            [rows addObject:@{@"name":[@"route_boundary_" stringByAppendingString:mode],@"passed":@YES}];
        } @catch(NSException *e) {[rows addObject:@{@"name":[@"route_boundary_" stringByAppendingString:mode],@"passed":@NO,@"reason":e.reason ?: e.name}];}
        @finally {if(r) RSClose(r);}
    }
    return rows;
}
