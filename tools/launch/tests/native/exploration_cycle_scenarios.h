// Real ordinary Feedback -> Model -> Player -> recovery verification. The
// transport supplies synthetic pages; no device navigation is being claimed.
#import "PGTreeIntegrity.h"
@interface PGModel (PGExplorationCycleContract)
@property (nonatomic, readonly) BOOL explorationExhausted;
@property (nonatomic, readonly) NSString *explorationExhaustionReason;
@end
@interface PGCycleTestConfig : NSObject
@property (nonatomic) BOOL skipRestart;
@end
@implementation PGCycleTestConfig
@end
static void CycleRunnerEnd(PGModel *model, PGEventLog *events, BOOL restartAllowed)
{
    PGCycleTestConfig *config=[PGCycleTestConfig new];config.skipRestart=!restartAllowed;
    NSString *endReason=@"duration";BOOL modelClick=YES;
    // Compile the real Runner exit branch, including its loop break, rather
    // than reconstructing its diagnostic fields in this test.
    while(YES)
    {
#include "runner_exploration_exhaustion.inc"
        break;
    }
    Check([endReason isEqual:@"exploration_exhausted"],@"The actual Runner branch must finish explicitly on exhausted exploration");
}
static void CycleObserve(PGExplorationFeedback *feedback, PGRecoveryProbe *probe,
                         PGStepScreen *screen, NSTimeInterval *now)
{
    *now += .25;
    screen.captureStartedAt = *now;
    screen.observationID = NSUUID.UUID.UUIDString;
    *now += .01;
    [feedback beginStep];
    [probe observeScreen:screen decision:nil foreground:YES];
    if([probe shouldWaitForVerification]) [feedback holdForRecoveryVerificationWithScreen:screen];
    else [feedback observeScreen:screen];
    [feedback finishStep];
}

static NSArray *PGExplorationCycleScenarios(void)
{
    NSMutableArray *rows = [NSMutableArray new];
    for(NSNumber *pageCount in @[@1, @2, @3, @4, @5, @(-2), @(-3), @(-4), @(-5)])
    {
        PGResetTestTransport();
        NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        PGPreparationLog *log = [[PGPreparationLog alloc] initWithDirectory:dir];
        __block NSTimeInterval now = 100;
        log.clock = ^NSTimeInterval { return now; };
        NSString *name=pageCount.integerValue>0 ? [NSString stringWithFormat:@"exploration_cycle_%@_pages",pageCount] :
            @{@(-2):@"exploration_cycle_restart_success",@(-3):@"exploration_cycle_restart_terminate_failure",
                @(-4):@"exploration_cycle_restart_launch_failure",@(-5):@"exploration_cycle_restart_safety_denial"}[pageCount];
        @try
        {
            BOOL restartAllowed=pageCount.integerValue<0;
            BOOL denied=pageCount.integerValue == -5;
            BOOL failed=pageCount.integerValue == -3 || pageCount.integerValue == -4;
            PGModel *model = [PGModel new]; model.skipRestart = !restartAllowed;
            [model setValue:[PGCandidateDeterministicSelector new] forKey:@"selector"];
            PGExplorationFeedback *feedback = [[PGExplorationFeedback alloc] initWithModel:model log:log clock:^NSTimeInterval { return now; }];
            PGRecoveryProbe *probe = [[PGRecoveryProbe alloc] initWithLog:log];
            PGBlockRecovery *ordinaryGuard=[PGBlockRecovery new];
            NSMutableArray *pages = [NSMutableArray new];
            for(NSUInteger i = 0; i < (restartAllowed ? 2 : pageCount.unsignedIntegerValue); i++)
                [pages addObject:CoreScreen([NSString stringWithFormat:@"Generic.Page%lu", (unsigned long)i],
                    @[CoreNode([NSString stringWithFormat:@"control.%lu", (unsigned long)i], @"Open", 40)])];
            PGStepScreen *screen = pages.firstObject;
            CycleObserve(feedback, probe, screen, &now);
            NSUInteger backStreak = 0, maxBackStreak = 0, diversions = 0;
            NSInteger restartTurn=-1;
            for(NSUInteger turn = 0; turn < 32; turn++)
            {
                [feedback beginStep];
                [feedback observeScreen:screen];
                Check([feedback recoveryForSignature:screen.activity guard:ordinaryGuard allowsRestart:restartAllowed]==nil,
                    @"Legacy single-page recovery must not preempt the semantic frontier or its loop budget");
                PGOperate *op = Choice(model, screen);
                if([model respondsToSelector:@selector(explorationExhausted)] && model.explorationExhausted) break;
                Check(op.act.length > 0, @"A stable admitted ordinary frame must produce a decision");
                if(restartTurn>=0)
                    Check(![op.restartSource isEqual:@"exploration_cycle"] && ![op.recoverySource isEqual:@"exploration_cycle"],
                        @"Successful or failed actual restart retains eight subsequent real attempts before another ladder");
                if([op.act isEqual:@"BACK"]) { backStreak++; maxBackStreak = MAX(maxBackStreak, backStreak); }
                else backStreak = 0;
                if([op.act hasPrefix:@"SWIPE"] && [op.recoverySource isEqual:@"exploration_cycle"]) diversions++;
                PGTargetReadinessStatus status = [feedback prepareOperate:op screen:screen];
                if([PGTargetReadiness supportsOperate:op])
                {
                    Check(status == PGTargetReadinessWait, @"New target requires one fresh preparation observation");
                    [feedback finishStep]; now += .25;
                    screen.captureStartedAt = now; screen.observationID = NSUUID.UUID.UUIDString;
                    Observe(feedback, screen);
                    Check([feedback prepareOperate:op screen:screen] == PGTargetReadinessReady,
                        @"Stable synthetic target must become ready on an independent observation");
                }
                else Check(status == PGTargetReadinessReady, @"A nonpoint recovery needs no target preparation");
                if([op.act isEqual:@"RESTART"])
                {
                    XCUIApplication *app=[XCUIApplication new];app.state=XCUIApplicationStateRunningForeground;
                    PGTestLifecycleFailure=pageCount.integerValue == -3 ? @"terminate" : (pageCount.integerValue == -4 ? @"launch" : nil);
                    // Planning allowed restart; a stricter execution policy
                    // independently quarantines an invalid source tree.
                    PGExecutionPolicy *policy=[[PGExecutionPolicy alloc] initWithAllowsRestart:YES];
                    if(denied) [policy observeTreeIntegrity:[PGTreeIntegrity integrityFromFields:@{
                        @"version":@1,@"scope":@"parsed_tree",@"status":@"invalid",
                        @"rejected_subtrees":@1,@"reasons":@{@"visibility":@1}}]];
                    PGExecutionReceipt *receipt=nil;
                    PGOperateResult result=[PGOperatePlayer traceOperate:op nodes:screen.nodes inApp:app cases:nil log:log timeoutMillis:8000
                        resolveElement:YES screen:screen.screenSize policy:policy receipt:&receipt];
                    Check(denied ? (result==PGOperateResultSkipped && !receipt.injectionAttempted && op.restartID.length==0) :
                        failed ? (result==PGOperateResultExecutionFailed && receipt.injectionAttempted && op.restartID.length==0) :
                        (result==PGOperateResultSuccess && receipt.injectionAttempted && op.restartID.length>0),
                        @"Actual lifecycle success, transport failure and final safety denial retain distinct receipts");
                    if(op.restartID.length>0) [model confirmCycleRestart];
                    [feedback noteExecution:op result:result screen:screen receipt:receipt];[feedback finishStep];restartTurn=(NSInteger)turn;
                    PGTestLifecycleFailure=nil;PGTestBackgroundOnStateRead=0;
                }
                else CoreInject(feedback, op, screen, log, NO);
                Check(restartAllowed ? PGTestTerminateCount<=1 : (PGTestTerminateCount==0 && PGTestLaunchCount==0), @"Restart policy and real-attempt cooldown must remain effective");
                screen = pages[(turn + 1) % pages.count];
                for(NSUInteger observation = 0; observation < 4; observation++) CycleObserve(feedback, probe, screen, &now);
                if(restartTurn>=0 && (NSInteger)turn-restartTurn>=8)
                {
                    PGOperate *next=Choice(model,screen);
                    Check([next.recoverySource isEqual:@"exploration_cycle"] && [next.act isEqual:@"SWIPE_UP"],
                        @"The next bounded direction ladder is eligible after exactly eight subsequent attempts");
                    break;
                }
            }
            Check(diversions > 0 && maxBackStreak < 16,
                @"Exhausted one/two/three-page loops must change direction within a finite attempt budget");
            Check(restartAllowed ? (denied ? (PGTestTerminateCount==0 && PGTestLaunchCount==0 && model.explorationExhausted &&
                    [model.explorationExhaustionReason isEqual:@"restart_not_injected"]) :
                    (PGTestTerminateCount==1 && PGTestLaunchCount==(pageCount.integerValue == -3 ? 0 : 1))) : model.explorationExhausted,
                @"Restart-disabled exhaustion is explicit; an allowed restart has a finite actual-attempt cooldown");
            Check(model.graph.states.count == pages.count, @"Repeating navigation cannot fabricate new pages");
            if(!restartAllowed || denied)
            {
                CycleRunnerEnd(model,log,restartAllowed);
                NSDictionary *end=log.rows.lastObject;
                Check([end[@"event_type"] isEqual:@"exploration_exhausted"] &&
                    [end[@"reason"] isEqual:denied ? @"restart_not_injected" : @"no_reachable_frontier_restart_disabled"] &&
                    [end[@"allows_restart"] boolValue]==restartAllowed && [end[@"end_reason"] isEqual:@"exploration_exhausted"],
                    @"Runner preserves model exhaustion reason, configured policy and end reason");
            }
            [rows addObject:@{@"name":name,
                @"passed": @YES, @"max_back_streak": @(maxBackStreak), @"direction_changes": @(diversions), @"events": log.rows ?: @[]}];
        }
        @catch(NSException *e) { [rows addObject:@{@"name":name, @"passed": @NO, @"reason": e.reason ?: e.name, @"events": log.rows ?: @[]}]; }
        [log finish]; [[NSFileManager defaultManager] removeItemAtPath:dir error:NULL];
    }
    PGResetTestTransport();
    NSString *positiveDir=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    PGPreparationLog *positiveLog=[[PGPreparationLog alloc] initWithDirectory:positiveDir];
    @try
    {
        __block NSTimeInterval now=100;positiveLog.clock=^NSTimeInterval{return now;};
        PGModel *model=[PGModel new];model.skipRestart=YES;
        [model setValue:[PGCandidateDeterministicSelector new] forKey:@"selector"];
        PGExplorationFeedback *feedback=[[PGExplorationFeedback alloc] initWithModel:model log:positiveLog clock:^NSTimeInterval{return now;}];
        PGRecoveryProbe *probe=[[PGRecoveryProbe alloc] initWithLog:positiveLog];PGBlockRecovery *guard=[PGBlockRecovery new];
        NSMutableArray *nodes=[NSMutableArray new];
        for(NSUInteger i=0;i<8;i++)
        {
            PGElementNode *n=CoreNode([NSString stringWithFormat:@"branch.%lu",(unsigned long)i],@"Open",20);
            n.rect=(PGElementRect){20+(NSInteger)(i%4)*90,100+(NSInteger)(i/4)*70,60,44};[nodes addObject:n];
        }
        PGStepScreen *screen=CoreScreen(@"Generic.MultiBranch",nodes);CycleObserve(feedback,probe,screen,&now);
        NSMutableSet *attempted=[NSMutableSet new];
        for(NSUInteger i=0;i<8;i++)
        {
            Observe(feedback,screen);
            Check([feedback recoveryForSignature:@"same-page" guard:guard allowsRestart:NO]==nil,
                @"Eight distinct untried targets on one page must not be preempted by the old four-step guard");
            PGOperate *op=Choice(model,screen);
            Check([op.act isEqual:@"CLICK"] && ![attempted containsObject:op.actionID],@"Continuing breadth chooses a distinct remaining branch");
            [attempted addObject:op.actionID];
            Check([feedback prepareOperate:op screen:screen]==PGTargetReadinessWait,@"Each new point choice first waits");
            [feedback finishStep];now+=.25;screen.captureStartedAt=now;screen.observationID=NSUUID.UUID.UUIDString;Observe(feedback,screen);
            Check([feedback prepareOperate:op screen:screen]==PGTargetReadinessReady,@"Independent stable observation admits the current branch");
            CoreInject(feedback,op,screen,positiveLog,NO);
            for(NSUInteger j=0;j<2;j++) CycleObserve(feedback,probe,screen,&now);
        }
        Check(PGTestTapCount==8 && !model.explorationExhausted,@"Breadth preservation is backed by eight actual Player injections");
        [rows addObject:@{@"name":@"exploration_cycle_preserves_eight_same_page_branches",@"passed":@YES,@"events":positiveLog.rows ?: @[]}];
    }
    @catch(NSException *e) {[rows addObject:@{@"name":@"exploration_cycle_preserves_eight_same_page_branches",@"passed":@NO,@"reason":e.reason ?: e.name,@"events":positiveLog.rows ?: @[]}];}
    [positiveLog finish];[[NSFileManager defaultManager] removeItemAtPath:positiveDir error:NULL];
    for(NSString *mode in @[@"observations", @"zero_injection", @"duplicate_receipt", @"new_targets"])
    {
        @try
        {
            PGModel *model = [PGModel new]; model.skipRestart = YES;
            [model setValue:[PGCandidateDeterministicSelector new] forKey:@"selector"];
            NSMutableArray *events = [NSMutableArray new];
            model.planningEventHandler = ^(NSDictionary *event) { [events addObject:event]; };
            NSMutableArray *nodes = [NSMutableArray new];
            for(NSUInteger i = 0; i < ([mode isEqual:@"new_targets"] ? 32 : 1); i++)
            {
                PGElementNode *n=CoreNode([NSString stringWithFormat:@"target.%lu", (unsigned long)i],@"Open",20);
                n.rect=(PGElementRect){20+(NSInteger)(i%4)*90,100+(NSInteger)(i/4)*70,60,44};[nodes addObject:n];
            }
            [model observePlanningNodes:nodes activity:@"Generic.Host"];
            PGOperate *first = nil;
            for(NSUInteger i = 0; i < 32; i++)
            {
                PGOperate *op = [model operateForNodes:nodes activity:@"Generic.Host"];
                if([mode isEqual:@"new_targets"] || ([mode isEqual:@"duplicate_receipt"] && i == 0))
                { first = op; [model notePlanningExecution:op succeeded:YES attempted:YES executionID:[NSString stringWithFormat:@"real.%lu", (unsigned long)i]]; }
                else if([mode isEqual:@"zero_injection"])
                    [model notePlanningExecution:op succeeded:NO attempted:NO executionID:[NSString stringWithFormat:@"cancel.%lu", (unsigned long)i]];
                if([mode isEqual:@"duplicate_receipt"])
                    [model notePlanningExecution:first succeeded:YES attempted:YES executionID:@"real.0"];
                [model observePlanningNodes:nodes activity:@"Generic.Host"];
                Check(![op.recoverySource isEqual:@"exploration_cycle"],
                    @"Waits, cancelled/duplicate receipts and continuing new-target exploration cannot exhaust a loop budget");
            }
            for(NSDictionary *event in events) Check(![event[@"stage"] isEqual:@"cycle"], @"No false loop recovery may be requested");
            [rows addObject:@{@"name": [@"exploration_cycle_preserves_" stringByAppendingString:mode], @"passed": @YES}];
        }
        @catch(NSException *e) { [rows addObject:@{@"name": [@"exploration_cycle_preserves_" stringByAppendingString:mode], @"passed": @NO, @"reason": e.reason ?: e.name}]; }
    }
    @try
    {
        // Seed already-confirmed graph facts to test the production planner's
        // route priority. This does not claim device acquisition of these edges.
        PGModel *model=[PGModel new];model.skipRestart=YES;
        [model setValue:[PGCandidateDeterministicSelector new] forKey:@"selector"];
        NSMutableArray *layouts=[NSMutableArray new],*activities=[NSMutableArray new],*states=[NSMutableArray new],*keys=[NSMutableArray new];
        for(NSUInteger i=0;i<13;i++)
        {
            PGElementNode *link=CoreNode(@"link",@"Open",40);
            NSArray *nodes=i==0 ? @[link,CoreNode(@"spare",@"Untried branch",220)] : @[link];
            NSString *activity=[NSString stringWithFormat:@"Generic.Route%lu",(unsigned long)i];
            [layouts addObject:nodes];[activities addObject:activity];
            [model observePlanningNodes:nodes activity:activity];
            PGState *state=nil;for(PGState *s in model.graph.states) if([s.key isEqual:model.planningState.pageKey]) state=s;
            NSString *key=[model.planningState actionKeyForNode:link];
            NSMutableSet *available=[NSMutableSet setWithObject:key];
            if(i==0) [available addObject:[model.planningState actionKeyForNode:nodes.lastObject]];
            [model.graph noteAvailableActionIDs:available forState:state];[model.graph noteAttemptedActionID:key inState:state];
            [states addObject:state];[keys addObject:key];
        }
        NSArray *last=layouts.lastObject;NSString *lastActivity=activities.lastObject;
        // One observed ineffective fallback now arms the direction ladder.
        // Installing a reachable route must still outrank that armed ladder.
        for(NSUInteger i=0;i<1;i++)
        {
            PGOperate *op=[model operateForNodes:last activity:lastActivity];
            Check([op.act isEqual:@"BACK"],@"A disconnected exhausted graph retains its first safe fallback");
            [model notePlanningExecution:op succeeded:YES attempted:YES executionID:[NSString stringWithFormat:@"stall.%lu",(unsigned long)i]];
            [model observePlanningNodes:last activity:lastActivity];
        }
        for(NSUInteger i=1;i<13;i++) [model.graph addTransitionFrom:states[i] actionID:keys[i] to:states[i-1]];
        for(NSInteger i=12;i>0;i--)
        {
            PGOperate *op=[model operateForNodes:layouts[(NSUInteger)i] activity:activities[(NSUInteger)i]];
            Check([op.actionID isEqual:keys[(NSUInteger)i]] && ![op.recoverySource isEqual:@"exploration_cycle"],
                @"A decreasing twelve-hop confirmed route to remaining work must outrank cycle recovery");
            [model notePlanningExecution:op succeeded:YES attempted:YES executionID:[NSString stringWithFormat:@"route.%ld",(long)i]];
            for(NSUInteger observation=0;observation<2;observation++) [model observePlanningNodes:layouts[(NSUInteger)i-1] activity:activities[(NSUInteger)i-1]];
        }
        PGOperate *next=[model operateForNodes:layouts.firstObject activity:activities.firstObject];
        Check([next.actionID isEqual:[model.planningState actionKeyForNode:[layouts.firstObject lastObject]]] && next.rect.left==220,
            @"The long return must actually select the remaining branch");
        [rows addObject:@{@"name":@"exploration_cycle_preserves_twelve_hop_frontier_route",@"passed":@YES}];
    }
    @catch(NSException *e) {[rows addObject:@{@"name":@"exploration_cycle_preserves_twelve_hop_frontier_route",@"passed":@NO,@"reason":e.reason ?: e.name}];}
    @try
    {
        PGModel *model=[PGModel new];model.skipRestart=YES;
        NSArray *nodes=@[CoreNode(@"only",@"Open",40)];
        NSMutableArray *events=[NSMutableArray new];model.planningEventHandler=^(NSDictionary *e){[events addObject:e];};
        [model observePlanningNodes:nodes activity:@"Generic.Host"];
        NSUInteger declined=0;
        for(NSUInteger i=0;i<24;i++)
        {
            PGOperate *op=[model operateForNodes:nodes activity:@"Generic.Host"];
            if(model.explorationExhausted) break;
            BOOL escape=[op.recoverySource isEqual:@"exploration_cycle"];
            [model notePlanningExecution:op succeeded:!escape attempted:!escape executionID:[NSString stringWithFormat:@"receipt.%lu",(unsigned long)i]];
            if(escape) declined++;
            [model observePlanningNodes:nodes activity:@"Generic.Host"];
        }
        Check(declined==3 && model.explorationExhausted, @"Each denied escape request consumes its finite stage without pretending injection");
        NSNumber *atFirstEscape=nil;
        for(NSDictionary *e in events) if([e[@"stage"] isEqual:@"cycle"] && [e[@"phase"] isEqual:@"escape"])
        {
            if(atFirstEscape==nil) atFirstEscape=e[@"stagnant_attempts"];
            Check([e[@"stagnant_attempts"] isEqual:atFirstEscape],@"Denied escapes must not increase actual stagnant attempt count");
        }
        Check(atFirstEscape!=nil,@"The finite denial test must observe an actual escape request");
        [rows addObject:@{@"name":@"exploration_cycle_denied_escapes_are_finite",@"passed":@YES}];
    }
    @catch(NSException *e) {[rows addObject:@{@"name":@"exploration_cycle_denied_escapes_are_finite",@"passed":@NO,@"reason":e.reason ?: e.name}];}
    return rows;
}
