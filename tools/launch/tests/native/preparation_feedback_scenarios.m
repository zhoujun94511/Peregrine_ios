#import "preparation_feedback_scenarios.h"
#import "PGExplorationFeedback.h"
#import "PGOperateChoice.h"
#import "PGBlockRecovery.h"
#import "PGExecutionReceipt.h"
#import "PGOverlayGate.h"
#import "PGRecoveryProbe.h"
#import "PGRecoveryLedger.h"

// The frozen pre-fix runner uses interrupt at this exact recovery boundary.
// This compatibility dispatch lets the same real-feedback scenario exercise
// that old path and the new production handoff, rather than fail compilation.
@interface PGExplorationFeedback (PGPreparationRecoveryContract)
- (void)prepareForOrdinaryRecovery:(PGOperate *)operate;
- (void)noteOrdinaryRecoveryExecution:(PGOperate *)operate result:(PGOperateResult)result receipt:(PGExecutionReceipt *)receipt;
@end
static void RecoveryBoundary(PGExplorationFeedback *feedback, PGOperate *operate)
{
    if([feedback respondsToSelector:@selector(prepareForOrdinaryRecovery:)])
        [feedback prepareForOrdinaryRecovery:operate];
    else [feedback interrupt];
}
static void RecoveryResult(PGExplorationFeedback *feedback, PGOperate *operate, PGOperateResult result, PGExecutionReceipt *receipt)
{
    // Explicit runner recovery is not a model choice and must not create a
    // model outcome. Older runners had no receipt callback at this boundary.
    if([feedback respondsToSelector:@selector(noteOrdinaryRecoveryExecution:result:receipt:)])
        [feedback noteOrdinaryRecoveryExecution:operate result:result receipt:receipt];
}

@interface PGPreparationLog : PGEventLog
@property NSMutableArray *rows;
@property (nonatomic, copy) NSTimeInterval (^clock)(void);
@end
@implementation PGPreparationLog
- (NSTimeInterval)currentUptime { return self.clock ? self.clock() : [super currentUptime]; }
- (void)recordEventType:(NSString *)type fields:(NSDictionary *)fields
{
    [super recordEventType:type fields:fields];
    if(!self.rows) self.rows=[NSMutableArray array];
    NSMutableDictionary *row=[fields mutableCopy] ?: [NSMutableDictionary dictionary];
    row[@"event_type"]=type;[self.rows addObject:row];
}
@end
static void Check(BOOL ok, NSString *reason)
{ if(!ok) @throw [NSException exceptionWithName:@"PreparationFeedback" reason:reason userInfo:nil]; }
static PGElementNode *Node(NSString *label, NSInteger x)
{
    PGElementNode *n=[PGElementNode new];n.type=@"Button";n.identifier=@"";n.label=label;n.value=@"";
    n.controller=@"";n.rect=(PGElementRect){x,200,80,44};n.visible=YES;n.enabled=@YES;
    n.clickable=YES;n.interactive=YES;n.children=@[];return n;
}
static PGStepScreen *Screen(BOOL safe)
{
    PGStepScreen *s=[PGStepScreen new];s.source=@"snapshot";s.usePoints=YES;s.hierarchyInspected=YES;
    s.activity=@"Generic.Host";s.screenSize=CGSizeMake(390,844);s.pixelSize=s.screenSize;
    // A disabled ordinary overlay remains a readiness occluder; it is not a
    // purchase/protected scene and must not itself enter the candidate pool.
    PGElementNode *a=Node(@"Alpha",20),*cover=Node(@"Temporarily unavailable",20);cover.enabled=@NO;
    s.nodes=safe ? @[a,cover,Node(@"Beta",220)] : @[a,cover];
    [PGElementNode assignPaths:s.nodes parentPath:@""];return s;
}
static PGOperate *Choice(PGModel *m, PGStepScreen *s)
{
    return [PGOperateChoice operateForNodes:s.nodes tree:@"{\"source\":\"xcui-snapshot-tree\"}" cycle:[PGActionCycle new]
        model:m preference:nil session:nil activity:s.activity actionSource:0 screen:s.screenSize];
}
static void Observe(PGExplorationFeedback *f, PGStepScreen *s)
{ [f beginStep];[f observeScreen:s]; }
static NSInteger Visits(PGModel *m, NSString *key)
{ return [[[[m.selector valueForKey:@"memory"] objectForKey:key] valueForKey:@"visits"] integerValue]; }

#include "candidate_preference_scenarios.h"
#include "common_core_scenarios.h"
#include "preparation_scope_scenarios.h"
#include "exploration_cycle_scenarios.h"
#include "frontier_escape_scenarios.h"
#define PG_PREPARATION_INCLUDES_FRONTIER_SCENARIOS 1
#include "frontier_learning_scenarios.h"
#include "visual_continuity_scenarios.h"
#include "cross_source_guard_scenarios.h"
#include "planning_receipt_scenarios.h"
#include "receipt_attribution_scenarios.h"
#include "binding_query_feedback_scenarios.h"
#include "binding_budget_feedback_scenarios.h"
#include "route_replay_scenarios.h"
#include "route_cost_feedback_scenarios.h"
#include "route_context_scenarios.h"
#include "affordance_continuity_scenarios.h"
#include "point_diversity_scenarios.h"
#include "route_goal_scenarios.h"
#include "route_switch_scenarios.h"
#include "candidate_rejection_scenarios.h"
#include "row_context_scenarios.h"
#include "preparation_center_scenarios.h"
#include "metamorphic_route_scenarios.h"
#include "source_continuity_scenarios.h"
#include "form_role_scenarios.h"
#if __has_include("PGExplorationState.h")
#include "graph_frontier_scenarios.h"
#include "route_cost_graph_scenarios.h"
#include "common_state_scenarios.h"
#endif

NSArray<NSDictionary *> *PGPreparationFeedbackScenarios(void)
{
    NSMutableArray *results=[NSMutableArray array];
    [results addObjectsFromArray:PGRouteSwitchScenarios()];
    [results addObjectsFromArray:PGRouteGoalScenarios()];
    [results addObjectsFromArray:PGPreparationCenterScenarios()];
    [results addObjectsFromArray:PGRowContextScenarios()];
    [results addObjectsFromArray:PGCandidateRejectionScenarios()];
    [results addObjectsFromArray:PGPointDiversityScenarios()];
    [results addObjectsFromArray:PGPreparationScopeScenarios()];
    [results addObjectsFromArray:PGAffordanceContinuityScenarios()];
    [results addObjectsFromArray:PGRouteContextScenarios()];
    [results addObjectsFromArray:PGRouteContextReviewScenarios()];
    [results addObjectsFromArray:PGRouteCostFeedbackScenarios()];
    [results addObjectsFromArray:PGRouteCostChoiceScenarios()];
    [results addObjectsFromArray:PGRouteCostGraphScenarios()];
    [results addObjectsFromArray:PGSourceContinuityScenarios()];
    [results addObjectsFromArray:PGBindingBudgetFeedbackScenarios()];
    [results addObjectsFromArray:PGRouteReplayScenarios()];
    [results addObjectsFromArray:PGMetamorphicRouteScenarios()];
    [results addObjectsFromArray:PGReceiptAttributionScenarios()];
    [results addObjectsFromArray:PGVisualContinuityScenarios()];
    [results addObjectsFromArray:PGBindingQueryFeedbackScenarios()];
    for(NSString *mode in @[@"rollback_zero_injection",@"safe_candidate_player",@"cooldown_expires",@"page_isolation",
        @"source_boundary",@"protected_boundary",@"cancel_not_execution_stall",@"all_candidates_bounded",
        @"injection_failure_keeps_visits",@"skipped_unknown_keeps_visits",@"ordinary_no_progress_recovery",
        @"dynamic_status_bounded",@"dynamic_control_labels_bounded",@"new_page_safe_attempt",
        @"recovery_back_not_progress",@"model_back_not_progress",@"recovery_verification_keeps_budget",
        @"post_exhaustion_finite_recovery",@"recovery_boundary_releases",@"recovery_confirmed_progress",
        @"post_exhaustion_animated_finite_recovery",@"recovery_source_boundary_releases",
        @"recovery_unread_boundary_releases",@"recovery_lifecycle_boundary_releases",
        @"recovery_command_failure_bounded",@"recovery_model_lifecycle_boundary_releases"])
    {
        PGResetTestTransport();
        NSString *directory=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        PGPreparationLog *log=[[PGPreparationLog alloc] initWithDirectory:directory];
        @try {
            __block NSTimeInterval clock=NSProcessInfo.processInfo.systemUptime;
            log.clock=^NSTimeInterval{return clock;};
            PGModel *m=[PGModel new];m.skipRestart=YES;
            PGExplorationFeedback *f=[[PGExplorationFeedback alloc] initWithModel:m log:log clock:^NSTimeInterval{return clock;}];
            PGBlockRecovery *guard=[PGBlockRecovery new];PGStepScreen *s=Screen(YES);
            XCUIApplication *gateApp=[XCUIApplication new];gateApp.state=XCUIApplicationStateRunningForeground;
            PGOverlayDecision *ordinary=[[PGOverlayGate new] decisionForScreen:s application:gateApp];
            Check(ordinary.action==PGOverlayActionNone,@"Real OverlayGate must admit this ordinary scene before Choice");
            Observe(f,s);m.selector.target=@"Alpha";PGOperate *a=Choice(m,s);m.selector.target=nil;
            Check([a.text isEqual:@"Alpha"],@"Production Choice/Model must select requested ordinary candidate");
            Check([f prepareOperate:a screen:s]==PGTargetReadinessCancelled,@"Existing covered-target rejection must remain");
            Check(PGTestTapCount==0,@"Cancelled preparation must never inject");[f finishStep];
            if([mode isEqual:@"rollback_zero_injection"])
            {
                Check(m.selector.storedStepCount==0 && Visits(m,a.actionID)==0,@"Zero-injection cancellation must rollback this provisional choice");
                [f prepareOperate:a screen:s];
                Check(m.selector.storedStepCount==0 && Visits(m,a.actionID)==0,@"Same cancellation cannot rollback twice");
                Check(m.graph.transitions.count==0,@"Cancelled choice must not form an executed edge");
            }
            else if([mode isEqual:@"safe_candidate_player"])
            {
                Observe(f,s);Check(!m.selector.nodeEligibility(s.nodes[0]),@"Cancelled target must cool on its current ordinary page");
                PGOperate *b=Choice(m,s);Check([b.text isEqual:@"Beta"],@"Other safe candidate must be selectable immediately");
                Check([f prepareOperate:b screen:s]==PGTargetReadinessWait,@"Safe candidate still requires stability");[f finishStep];
                Observe(f,s);Check(f.pendingOperate==b && [f prepareOperate:b screen:s]==PGTargetReadinessReady,@"Readiness must retain the safe plan");
                XCUIApplication *app=[XCUIApplication new];app.state=XCUIApplicationStateRunningForeground;
                XCUIElement *live=[XCUIElement new];live.elementType=XCUIElementTypeButton;live.exists=YES;live.enabled=YES;
                live.identifier=@"";live.label=@"Beta";live.value=@"";live.frame=CGRectMake(220,200,80,44);
                PGTestElements=@[live];PGTestSnapshotNodes=s.nodes;
                PGExecutionReceipt *receipt=nil;
                PGOperateResult result=[PGOperatePlayer traceOperate:b nodes:s.nodes inApp:app cases:nil log:log timeoutMillis:8000
                    resolveElement:NO screen:s.screenSize policy:[[PGExecutionPolicy alloc] initWithAllowsRestart:NO] receipt:&receipt];
                [f noteExecution:b result:result screen:s receipt:receipt];
                Check(result==PGOperateResultSuccess && receipt.injectionAttempted && PGTestTapCount==1,@"Only safe Beta may reach the real Player transport");
                Check(m.selector.storedStepCount==1,@"Only the executed candidate remains counted");
                NSDictionary *metrics=[log.anomalies fields][@"anomalies"];
                Check([metrics[@"preparation_cancelled"] integerValue]==1 && [metrics[@"preparation_execution_resets"] integerValue]==1 &&
                    [metrics[@"preparation_budget_exits"] integerValue]==0,@"Real anomaly aggregation must distinguish cancellation, successful injection reset and no budget exit");
            }
            else if([mode isEqual:@"cooldown_expires"] || [mode isEqual:@"page_isolation"])
            {
                Observe(f,s);Check(!m.selector.nodeEligibility(s.nodes[0]),@"Current cancelled target must be briefly avoided");
                if([mode isEqual:@"page_isolation"]) {s.nodes[0].label=@"Gamma";s.nodes[2].label=@"Delta";}
                else clock+=5;
                Observe(f,s);Check(m.selector.nodeEligibility(s.nodes[0]),@"A changed page or expired cooldown must permit retry, despite same old actionID");
            }
            else if([mode isEqual:@"source_boundary"] || [mode isEqual:@"protected_boundary"])
            {
                s=Screen(YES);s.nodes=@[s.nodes.lastObject];Observe(f,s);PGOperate *b=Choice(m,s);
                Check([f prepareOperate:b screen:s]==PGTargetReadinessWait,@"Boundary test starts with a queued safe plan");[f finishStep];
                if([mode isEqual:@"source_boundary"]) {s.source=@"stub";Observe(f,s);}
                else {PGOverlayDecision *d=[PGOverlayDecision new];d.action=PGOverlayActionOperate;d.outcomeScene=@"paywall";[f observeProtectedDecision:d];}
                Check(f.pendingOperate==nil,@"Source/protection boundary must not retain the old ordinary plan");
            }
            else if([mode isEqual:@"cancel_not_execution_stall"])
            {
                [guard noteSignature:@"same" allowsRestart:NO advance:YES];
                [guard noteSignature:@"same" allowsRestart:NO advance:YES];
                [guard noteSignature:@"same" allowsRestart:NO advance:YES];
                Observe(f,s);
                Check([f recoveryForSignature:@"same" guard:guard allowsRestart:NO]==nil,@"Preparation failure must not consume the fourth executed-stall opportunity");
            }
            else if([@[@"all_candidates_bounded",@"dynamic_status_bounded",@"dynamic_control_labels_bounded"] containsObject:mode])
            {
                s=Screen(NO);PGOperate *exit=nil;
                for(NSUInteger i=0;i<16 && exit==nil;i++)
                {
                    if([mode isEqual:@"dynamic_status_bounded"])
                    {
                        s=Screen(NO);PGElementNode *status=Node([NSString stringWithFormat:@"Live count %lu",(unsigned long)i],120);
                        status.type=@"StaticText";status.clickable=NO;status.interactive=NO;s.nodes=[s.nodes arrayByAddingObject:status];
                    }
                    if([mode isEqual:@"dynamic_control_labels_bounded"]) s.nodes[1].label=[NSString stringWithFormat:@"Status %lu",(unsigned long)i];
                    Observe(f,s);exit=[f recoveryForSignature:@"same" guard:guard allowsRestart:NO];
                    if(exit) break;
                    PGOperate *op=Choice(m,s);PGTargetReadinessStatus status=[f prepareOperate:op screen:s];
                    Check(status!=PGTargetReadinessReady,@"No unavailable candidate or model BACK may leak through while the independent preparation budget waits");
                    [f finishStep];clock+=.1;
                }
                Check([exit.recoverySource isEqual:@"preparation_budget"] && [exit.act isEqual:@"BACK"],@"Unpreparable candidates need a separate finite, non-restart escape");
                BOOL explained=NO;for(NSDictionary *e in log.rows) if([e[@"event_type"] isEqual:@"preparation_budget"] && [e[@"stage"] isEqual:@"exhausted"]) explained=YES;
                Check(explained && PGTestTapCount==0,@"Exhaustion must explain its own budget without unsafe taps");
                NSDictionary *metrics=[log.anomalies fields][@"anomalies"];
                Check([metrics[@"preparation_cancelled"] integerValue]>0 && [metrics[@"preparation_budget_exits"] integerValue]==1 &&
                    [metrics[@"preparation_execution_resets"] integerValue]==0,@"Aggregated budget_exits counts one BACK request, never a recovery success");
                if([mode isEqual:@"all_candidates_bounded"])
                    Check([metrics[@"preparation_waits"] integerValue]>0 && [metrics[@"preparation_retry_releases"] integerValue]>0,
                        @"Real waiting and expiry batch events must reach anomaly metrics");
            }
            else if([mode isEqual:@"new_page_safe_attempt"])
            {
                clock+=5;s=Screen(YES);s.nodes=@[s.nodes.lastObject];Observe(f,s);
                Check([f recoveryForSignature:@"same" guard:guard allowsRestart:NO]==nil,@"An arriving new ordinary page gets one safe candidate attempt before an old exhausted budget exits");
                PGOperate *b=Choice(m,s);Check([b.text isEqual:@"Beta"],@"New-page candidate can be chosen");
                Check([f prepareOperate:b screen:s]==PGTargetReadinessWait,@"New-page safety still requires two observations");[f finishStep];
                Observe(f,s);Check([f recoveryForSignature:@"same" guard:guard allowsRestart:NO]==nil,@"Pending safe candidate cannot be preempted by preparation exit");
                Check([f prepareOperate:b screen:s]==PGTargetReadinessReady,@"New safe candidate completes original readiness");
            }
            else if([@[@"recovery_back_not_progress",@"model_back_not_progress",@"recovery_verification_keeps_budget",
                      @"post_exhaustion_finite_recovery",@"recovery_boundary_releases",@"recovery_confirmed_progress",
                      @"post_exhaustion_animated_finite_recovery",@"recovery_source_boundary_releases",
                      @"recovery_unread_boundary_releases",@"recovery_lifecycle_boundary_releases",
                      @"recovery_command_failure_bounded",@"recovery_model_lifecycle_boundary_releases"] containsObject:mode])
            {
                s=Screen(NO);PGOperate *exit=nil;
                for(NSUInteger i=0;i<16 && exit==nil;i++)
                {
                    Observe(f,s);exit=[f recoveryForSignature:@"same" guard:guard allowsRestart:NO];
                    if(exit) break;
                    PGOperate *op=Choice(m,s);[f prepareOperate:op screen:s];[f finishStep];clock+=.5;
                }
                Check([exit.recoverySource isEqual:@"preparation_budget"],@"The real feedback must exhaust its preparation budget first");
                PGRecoveryProbe *probe=[[PGRecoveryProbe alloc] initWithLog:log];
                s.captureStartedAt=clock;s.observationID=NSUUID.UUID.UUIDString;clock+=.01;
                [probe observeScreen:s decision:nil foreground:YES];
                [log recordEventType:@"hang_detected" fields:@{@"reason":@"cycle_recovery",@"recovery":@"BACK"}];
                if([mode isEqual:@"model_back_not_progress"])
                {
                    // Model-cycle BACK is an ordinary Choice result and does
                    // not traverse PGTestRun's explicit recovery interruption.
                    exit=[PGOperate new];exit.act=@"BACK";exit.actionID=@"BACK";exit.recoverySource=@"model_cycle";
                    // The Runner cannot inject a fallback while all targets
                    // are still cooling. Admit a fresh observation after the
                    // existing cooldown; do not bypass real preparation.
                    clock+=3;Observe(f,s);
                    Check([f prepareOperate:exit screen:s]==PGTargetReadinessReady,
                        @"A model Back must traverse the same preparation boundary as the real Runner");
                }
                else RecoveryBoundary(f,exit);
                XCUIApplication *app=[XCUIApplication new];app.state=XCUIApplicationStateRunningForeground;
                PGTestSnapshotNodes=s.nodes;PGTestElements=@[];
                BOOL failedCommand=[mode isEqual:@"recovery_command_failure_bounded"];
                if(failedCommand) PGTestInjectionFailures=1;
                PGExecutionReceipt *receipt=nil;
                PGOperateResult result=[PGOperatePlayer traceOperate:exit nodes:s.nodes inApp:app cases:nil log:log timeoutMillis:8000
                    resolveElement:NO screen:s.screenSize policy:[[PGExecutionPolicy alloc] initWithAllowsRestart:NO] receipt:&receipt];
                Check((failedCommand ? result==PGOperateResultExecutionFailed : result==PGOperateResultSuccess) && receipt.injectionAttempted,
                    @"The actual BACK transport must supply its success/failure and injection receipt");
                if([mode isEqual:@"model_back_not_progress"]) [f noteExecution:exit result:result screen:s receipt:receipt];
                else RecoveryResult(f,exit,result,receipt);
                [f finishStep];
                if([mode isEqual:@"recovery_source_boundary_releases"] || [mode isEqual:@"recovery_unread_boundary_releases"] ||
                   [mode isEqual:@"recovery_lifecycle_boundary_releases"] || [mode isEqual:@"recovery_model_lifecycle_boundary_releases"])
                {
                    if([mode isEqual:@"recovery_source_boundary_releases"]) s.source=@"stub";
                    else if([mode isEqual:@"recovery_unread_boundary_releases"])
                    {s.hierarchyUnread=YES;[f beginStep];[f holdForRecoveryVerificationWithScreen:s];[f finishStep];s=Screen(NO);}
                    else if([mode isEqual:@"recovery_lifecycle_boundary_releases"])
                    {PGOperate *restart=[PGOperate new];restart.act=@"RESTART";RecoveryBoundary(f,restart);}
                    else
                    {
                        PGOperate *restart=[PGOperate restartWithSource:@"model_cycle"];
                        Check([f prepareOperate:restart screen:s]==PGTargetReadinessReady,
                            @"A model lifecycle command must be current before actual transport");
                        PGExecutionReceipt *restartReceipt=nil;
                        PGOperateResult restarted=[PGOperatePlayer traceOperate:restart nodes:s.nodes inApp:app cases:nil log:log timeoutMillis:8000
                            resolveElement:NO screen:s.screenSize policy:[[PGExecutionPolicy alloc] initWithAllowsRestart:YES] receipt:&restartReceipt];
                        Check(restarted==PGOperateResultSuccess && PGTestTerminateCount==1 && PGTestLaunchCount==1,
                            @"Actual model lifecycle transport must terminate and launch before checking feedback release");
                        [f noteExecution:restart result:restarted screen:s receipt:restartReceipt];
                    }
                    Observe(f,s);
                    Check([f recoveryForSignature:@"fresh" guard:[PGBlockRecovery new] allowsRestart:NO]==nil,
                        @"Source, unread or lifecycle interruption must not carry the old preparation escape");
                    Check(f.pendingOperate==nil,@"No old queued tap survives a released recovery boundary");
                    clock+=5;Observe(f,s);PGOperate *fresh=Choice(m,s);[f prepareOperate:fresh screen:s];[f finishStep];
                    clock+=5;Observe(f,s);
                    PGOperate *after=[f recoveryForSignature:@"fresh" guard:[PGBlockRecovery new] allowsRestart:NO];
                    if([mode isEqual:@"recovery_source_boundary_releases"] || [mode isEqual:@"recovery_unread_boundary_releases"])
                        Check(![after.recoverySource isEqual:@"preparation_budget"],
                            @"A producer change or ordinary unread frame releases targets but cannot rearm preparation BACK");
                    else Check([after.recoverySource isEqual:@"preparation_budget"],
                        @"A genuine full interruption gives new preparation failures their own escape");
                }
                else if([mode isEqual:@"recovery_boundary_releases"])
                {
                    PGOverlayDecision *protected=[PGOverlayDecision new];protected.action=PGOverlayActionOperate;protected.outcomeScene=@"paywall";
                    [f observeProtectedDecision:protected];s=Screen(NO);Observe(f,s);
                    Check([f recoveryForSignature:@"same" guard:[PGBlockRecovery new] allowsRestart:NO]==nil,
                        @"A genuine source/protected interruption releases the old failed episode");
                }
                else if([mode isEqual:@"recovery_confirmed_progress"])
                {
                    PGStepScreen *different=Screen(YES);different.nodes=@[Node(@"Different page",20),Node(@"Next action",220)];
                    [PGElementNode assignPaths:different.nodes parentPath:@""];
                    for(NSUInteger i=0;i<2;i++)
                    {
                        clock+=.7;different.captureStartedAt=clock;different.observationID=NSUUID.UUID.UUIDString;clock+=.01;
                        [probe observeScreen:different decision:nil foreground:YES];
                        if([probe shouldWaitForVerification]) {[f beginStep];[f holdForRecoveryVerificationWithScreen:different];[f finishStep];}
                    }
                    Check([log.recovery.lastFinishedEpisode[@"result"] isEqual:@"recovered"],@"Actual Probe/Ledger must confirm two fresh changed-page observations");
                    Observe(f,different);
                    BOOL confirmed=NO;for(NSDictionary *row in log.rows)
                        if([row[@"event_type"] isEqual:@"preparation_budget"] && [row[@"stage"] isEqual:@"progress"]) confirmed=YES;
                    Check(confirmed,@"Only matching confirmed recovery may release the retained preparation episode");
                }
                else
                {
                    BOOL animated=[mode isEqual:@"post_exhaustion_animated_finite_recovery"];
                    if(animated)
                    {
                        for(NSUInteger i=0;i<4;i++)
                        {
                            clock+=.7;s.captureStartedAt=clock;s.observationID=NSUUID.UUID.UUIDString;clock+=.01;
                            [probe observeScreen:s decision:nil foreground:YES];
                            if([probe shouldWaitForVerification]) {[f beginStep];[f holdForRecoveryVerificationWithScreen:s];[f finishStep];}
                        }
                        Check([log.recovery.lastFinishedEpisode[@"result"] isEqual:@"not_recovered"],
                            @"Real unchanged-page verification must finish before testing post-verification starvation");
                    }
                    if([mode isEqual:@"recovery_verification_keeps_budget"])
                    {
                        // Probe has already admitted this fresh ordinary screen;
                        // a verification hold must clear queued taps, not the
                        // unchanged preparation failure episode.
                        clock+=.1;s.captureStartedAt=clock;s.observationID=NSUUID.UUID.UUIDString;clock+=.01;
                        [probe observeScreen:s decision:nil foreground:YES];
                        Check([probe shouldWaitForVerification],@"The actual recovery Probe must hold the still-unchanged page");
                        [f beginStep];[f holdForRecoveryVerificationWithScreen:s];[f finishStep];
                    }
                    PGOperate *next=nil;BOOL unsafeBudgetBack=NO;
                    for(NSUInteger i=0;i<20;i++)
                    {
                        if(animated)
                        {
                            s=Screen(NO);PGElementNode *decoration=Node(@"Status",150+(NSInteger)(i%4)*30);
                            decoration.type=@"StaticText";decoration.clickable=NO;decoration.interactive=NO;
                            s.nodes=[s.nodes arrayByAddingObject:decoration];[PGElementNode assignPaths:s.nodes parentPath:@""];
                            s.fingerprint=100+i%4;
                        }
                        clock+=.8;Observe(f,s);
                        NSString *signature=animated ? [guard signatureForNodes:s.nodes fingerprint:s.fingerprint activity:s.activity] : @"same";
                        next=[f recoveryForSignature:signature guard:guard allowsRestart:NO];
                        if([next.recoverySource isEqual:@"preparation_budget"]) {unsafeBudgetBack=YES;break;}
                        if(next.act.length) break;
                        PGOperate *op=Choice(m,s);[f prepareOperate:op screen:s];[f finishStep];
                    }
                    Check(!unsafeBudgetBack,@"A returned BACK without page progress must not rearm the same preparation BACK budget");
                    if(failedCommand)
                        for(NSDictionary *row in log.rows)
                            Check(![row[@"stage"] isEqual:@"recovery_retained"],@"Failed commands cannot be counted as successful recovery returns");
                    if([mode isEqual:@"post_exhaustion_finite_recovery"] || animated || failedCommand)
                        Check(next.act.length>0 && ![next.act isEqual:@"WAIT"] && ![next.act isEqual:@"BACK"],
                            @"Keeping failure evidence must still reach a finite different recovery, not wait forever");
                }
            }
            else if([mode isEqual:@"injection_failure_keeps_visits"] || [mode isEqual:@"skipped_unknown_keeps_visits"])
            {
                s=Screen(YES);s.nodes=@[s.nodes.lastObject];Observe(f,s);PGOperate *b=Choice(m,s);
                Check([f prepareOperate:b screen:s]==PGTargetReadinessWait,@"First safe observation");[f finishStep];
                Observe(f,s);Check([f prepareOperate:b screen:s]==PGTargetReadinessReady,@"Safe action ready");
                PGOperateResult result=[mode isEqual:@"injection_failure_keeps_visits"]?PGOperateResultExecutionFailed:PGOperateResultSkipped;
                PGExecutionReceipt *receipt=[[PGExecutionReceipt alloc] initWithExecutionID:@"attempt" injectionAttempted:YES
                    finalState:XCUIApplicationStateRunningForeground finishedAt:clock];
                NSInteger before=Visits(m,b.actionID);[f noteExecution:b result:result screen:s receipt:receipt];
                Check(before>0 && Visits(m,b.actionID)==before,@"Attempted/unknown execution must not use zero-injection rollback");
            }
            else
            {
                // The admitted semantic planner owns its receipt/novelty
                // budget. This legacy contract belongs to pixel/unknown UI.
                s.usePoints=NO;s.source=@"screenshot";Observe(f,s);
                PGOperate *op=[PGOperate new];op.act=@"SWIPE_UP";
                PGOperate *recovery=nil;
                for(NSUInteger i=0;i<4;i++) {
                    [f noteExecution:op result:PGOperateResultSuccess screen:s];
                    Observe(f,s);recovery=[f recoveryForSignature:@"same" guard:guard allowsRestart:NO];
                }
                Check(recovery==nil,@"Receipt-less returns cannot spend the visual input budget");
                BOOL diverted=NO;
                for(NSUInteger i=0;i<12;i++) {
                    Observe(f,s);PGOperate *candidate=VCChoice(m,s);
                    PGOperate *chosen=[f guardVisualOperate:candidate screen:s signature:@"same"];
                    diverted|=chosen!=candidate;
                    VCInject(f,chosen,s,log);[f finishStep];
                }
                Check(diverted,@"Actual Player receipts must reach a finite visual direction change");
            }
            BOOL identified=NO;
            for(NSDictionary *e in log.rows) if([e[@"event_type"] isEqual:@"preparation_budget"] && [e[@"stage"] isEqual:@"cancelled"])
                identified=[e[@"advance_source"] isEqual:@"prepare_failure"] && [e[@"page_key"] length]>0 &&
                    [e[@"reason"] length]>0 && [e[@"act"] length]>0 && e[@"target"]!=nil &&
                    [e[@"cooldown_ms"] integerValue]>0 && [e[@"cooldown_observations"] integerValue]>0;
            Check(identified,@"Cancellation evidence must retain target, reason, current page and finite window");
            [results addObject:@{@"name":[@"preparation_" stringByAppendingString:mode],@"passed":@YES,
                @"metrics":[log.anomalies fields][@"anomalies"],@"events":log.rows ?: @[]}];
        } @catch(NSException *e) {
            [results addObject:@{@"name":[@"preparation_" stringByAppendingString:mode],@"passed":@NO,@"reason":e.reason ?: e.name,
                @"stack":e.callStackSymbols ?: @[]}];
        }
        [log finish];[[NSFileManager defaultManager] removeItemAtPath:directory error:NULL];
    }
    [results addObjectsFromArray:PGFormRoleScenarios()];
    [results addObjectsFromArray:CPCandidatePreferenceScenarios()];
    [results addObjectsFromArray:PGCommonCoreScenarios()];
    [results addObjectsFromArray:PGExplorationCycleScenarios()];
    [results addObjectsFromArray:PGFrontierEscapeScenarios()];
    [results addObjectsFromArray:PGFrontierCycleContinuationScenarios()];
    [results addObjectsFromArray:PGFrontierSamePagePriorityScenarios()];
    [results addObjectsFromArray:PGFrontierLearningScenarios()];
    [results addObjectsFromArray:PGCrossSourceGuardScenarios()];
    [results addObjectsFromArray:PGPlanningReceiptScenarios()];
#if __has_include("PGExplorationState.h")
    [results addObjectsFromArray:PGGraphFrontierScenarios()];
    [results addObjectsFromArray:PGCommonStateScenarios()];
#endif
    return results;
}
