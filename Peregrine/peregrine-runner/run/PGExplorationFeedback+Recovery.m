#import "PGExplorationFeedback+Recovery.h"
#import "PGActionOutcomeMemory.h"
#import "PGModel.h"
#import "PGVisualAttemptGuard.h"
#import "PGExecutionReceipt.h"
#import "PGRecoveryLedger.h"
#import "PGTreeIntegrity.h"
#import "PGPreparationBudget.h"

@interface PGExplorationFeedback (VisualContinuityPrivate)
- (void)resetVisualContinuity;
@end

@implementation PGExplorationFeedback (Recovery)

- (void)retainExternalOrigin
{
    if(_externalOriginTrusted)
    {
        [_model interruptPlanningForExternalExit];
    }
    BOOL retained = _externalOriginTrusted && [_outcomes observeExternalProcess];
    if(!retained) { [self interrupt]; return; }
    [self retainExternalStep];
}

- (void)retainExternalStep
{
    [self clearCandidatePreference];
    [_model interruptPlanning];
    _ordinaryPlanningEpisodeID=nil;_ordinaryPlanningExecutionID=nil;
    [_preparation interrupt];
    _ordinarySource = nil;
    _ordinaryStep = YES; // Retain only the correlation token across finally.
    _recoveryOpportunity = NO;
    _observedProgress = NO;
    [_readiness interrupt];
    [_model discardLatestOperate];
    [self recordOutcomes];
}

- (void)observeForeground:(PGForegroundWatch)process state:(XCUIApplicationState)state recovery:(PGAppWatchRecovery)recovery
{
    if(state == XCUIApplicationStateUnknown || state == XCUIApplicationStateNotRunning || recovery == PGAppWatchRecoveryRestart)
    {
        [self interrupt];
        return;
    }
    if(process == PGForegroundWatchTarget) return;
    if(state == XCUIApplicationStateRunningBackground || state == XCUIApplicationStateRunningBackgroundSuspended)
        [self retainExternalOrigin];
    else [self interrupt];
}

- (void)holdForRecoveryVerification
{
    if(_externalOriginTrusted && [_outcomes holdExternalReturn]) [self retainExternalStep];
    else [self interrupt];
}

- (void)holdForRecoveryVerificationWithScreen:(PGStepScreen *)screen
{
    NSDictionary *visualEpisode=_log.recovery.currentEpisode;
    if(_visualContinuityActive && _visualVerificationEpisodeID.length && _log.recovery.awaitingObservation &&
       [visualEpisode[@"episode_id"] isEqual:_visualVerificationEpisodeID] &&
       [visualEpisode[@"source"] isEqual:@"visual_uncertainty"] &&
       [visualEpisode[@"trigger"] isEqual:@"automatic_action"] &&
       [visualEpisode[@"origin_scene"] isEqual:@"ordinary"] &&
       [_visualSource isEqual:screen.source] && !screen.outside &&
       (screen.treeIntegrity==nil || screen.treeIntegrity.isValid))
    {
        [self clearCandidatePreference];_ordinaryStep=YES;_recoveryOpportunity=NO;
        [_model interruptPlanning];[_outcomes interrupt];[_readiness interrupt];
        return; // Preserve only the local input budget through bounded verification.
    }
    BOOL ordinaryFresh = screen.usePoints && !screen.hierarchyUnread && !screen.outside && screen.nodes.count > 0 &&
        (screen.treeIntegrity == nil || screen.treeIntegrity.isValid) &&
        ([screen.source isEqual:@"stub"] || ([screen.source isEqual:@"snapshot"] && screen.hierarchyInspected));
    NSDictionary *episode = _log.recovery.currentEpisode;
    // This method is called only after all ordinary gates. Preserve a real
    // model Back or directional escape's association across its existing
    // bounded verification. Otherwise its own wait forgets an ineffective
    // Back and reissues it between every swipe. Never retain a protected,
    // outside, explicit recovery or source-changing observation.
    if(ordinaryFresh && [_ordinarySource isEqual:screen.source] && _ordinaryPlanningEpisodeID.length &&
       [episode[@"episode_id"] isEqual:_ordinaryPlanningEpisodeID] && _log.recovery.awaitingObservation &&
       [episode[@"origin_scene"] isEqual:@"ordinary"] && [episode[@"trigger"] isEqual:@"automatic_action"] &&
       [@[@"exploration_exhausted",@"exploration_cycle"] containsObject:episode[@"source"] ?: @""])
    {
        [self clearCandidatePreference];_ordinaryStep=YES;
        // The same ordinary-looking tree may have been rejected by Probe
        // (duplicate, pre-command, future or not foreground). Retain only the
        // association while waiting; never turn it into a Model observation.
        if(![self consumePlanningRecoveryObservation:screen]) return;
        [_model observePlanningNodes:screen.explorationNodes activity:screen.activity];
        _outcomes.planningOutcome=_model.planningOutcome;
        [_outcomes observeNodes:screen.nodes activity:screen.activity ?: @"#admitted-foreground" readable:YES];
        [self recordOutcomes];return;
    }
    BOOL ordinaryUnknown=screen.source.length && !ordinaryFresh && !screen.outside &&
        (screen.treeIntegrity==nil || screen.treeIntegrity.isValid);
    if(_retainingPreparationRecovery && (ordinaryFresh || ordinaryUnknown) && screen.source.length &&
       _preparationRecoveryEpisodeID.length && [episode[@"episode_id"] isEqual:_preparationRecoveryEpisodeID] &&
       _log.recovery.awaitingObservation && [episode[@"origin_scene"] isEqual:@"ordinary"])
    {
        if(ordinaryFresh) [_preparation observeNodes:screen.nodes activity:screen.activity source:screen.source readable:YES];
        else [_preparation observeUnknownSource:screen.source];
        // This capture has passed every ordinary gate. Keep only failed
        // preparation accounting across a producer change, never a target,
        // queued command, model edge or execution permission.
        _ordinarySource=[screen.source copy];
        [self clearOrdinaryPlanKeepingPreparation];
        return;
    }
    if(![episode[@"trigger"] isEqual:@"protected_exit"] || [episode[@"origin_scene"] isEqual:@"outside"])
    {
        [self holdForRecoveryVerification];
        return;
    }
    NSString *identifier = episode[@"episode_id"];
    BOOL fresh = screen.usePoints && !screen.hierarchyUnread && !screen.outside && screen.nodes.count > 0 &&
        (screen.treeIntegrity == nil || screen.treeIntegrity.isValid) &&
        ([screen.source isEqual:@"stub"] || ([screen.source isEqual:@"snapshot"] && screen.hierarchyInspected));
    if(_log.recovery.awaitingObservation && fresh && identifier.length > 0 &&
       (_verificationEpisodeID == nil || [_verificationEpisodeID isEqual:identifier]) &&
       [_outcomes holdProtectedReturnForScene:episode[@"origin_scene"]])
    {
        _verificationEpisodeID = [identifier copy];
        [self retainExternalStep]; // Clears plans/model edge; retains only the outcome token.
    }
    else [self interrupt];
}

- (BOOL)consumePlanningRecoveryObservation:(PGStepScreen *)screen
{
    NSString *identifier=_log.recovery.planningObservationID;
    if(!identifier.length || ![identifier isEqual:screen.observationID] ||
       [identifier isEqual:_ordinaryPlanningObservationID]) return NO;
    _ordinaryPlanningObservationID=[identifier copy];
    return YES;
}

- (void)clearOrdinaryPlanKeepingPreparation
{
    [self clearCandidatePreference];
    [_model interruptPlanning];
    _ordinaryPlanningEpisodeID=nil;_ordinaryPlanningExecutionID=nil;
    _ordinaryStep=YES;_recoveryOpportunity=NO;_observedProgress=NO;
    _boundaryCancelledOperate=nil;_externalOriginTrusted=NO;_verificationEpisodeID=nil;
    _executionReadyOperate=nil;
    _protectedScene=nil;_finishedBeforeProtectedExecution=nil;
    [_readiness interrupt];[_outcomes interrupt];[_model discardLatestOperate];
}

- (void)prepareForOrdinaryRecovery:(PGOperate *)operate
{
    NSString *act=operate.act.uppercaseString;
    if(!_preparation.hasFailures || [@[@"RESTART",@"START",@"TERMINATE",@"HOME",@"SCHEMA"] containsObject:act ?: @""])
    { [self interrupt];return; }
    _retainingPreparationRecovery=YES;
    _preparationRecoveryEpisodeID=[_log.recovery.currentEpisode[@"episode_id"] copy];
    [self clearOrdinaryPlanKeepingPreparation];
    _ordinaryRecoveryOperate=operate;
}

- (void)noteOrdinaryRecoveryExecution:(PGOperate *)operate result:(PGOperateResult)result receipt:(PGExecutionReceipt *)receipt
{
    if(!_retainingPreparationRecovery || operate!=_ordinaryRecoveryOperate || !receipt.executionID.length ||
       [_executionReceipts containsObject:receipt.executionID]) return;
    NSDictionary *episode=_log.recovery.currentEpisode ?: _log.recovery.lastFinishedEpisode;
    if(_preparationRecoveryEpisodeID.length &&
       ![episode[@"episode_id"] isEqual:_preparationRecoveryEpisodeID]) return;
    _ordinaryRecoveryOperate=nil;
    if(_executionReceipts==nil) _executionReceipts=[NSMutableOrderedSet new];
    [_executionReceipts addObject:receipt.executionID];
    if(_executionReceipts.count>PGVisualHistoryLimit) [_executionReceipts removeObjectAtIndex:0];
    if([@[@"RESTART",@"START",@"TERMINATE",@"HOME",@"SCHEMA"] containsObject:operate.act.uppercaseString ?: @""] ||
       (receipt != nil && receipt.finalState != XCUIApplicationStateRunningForeground))
    { [self interrupt];return; }
    if(result == PGOperateResultSuccess && receipt.injectionAttempted)
        [_preparation noteRecoveryReturned];
    // A failed recovery attempt remains a failed episode; it grants neither
    // model reward nor a new preparation BACK budget.
    _recoveryOpportunity=YES;
}

- (void)interrupt
{
    _executionReadyOperate=nil;
    [self resetVisualContinuity];
    [self clearCandidatePreference];
    [_model interruptPlanning];
    _ordinaryPlanningEpisodeID=nil;_ordinaryPlanningExecutionID=nil;
    [_preparation interrupt];
    _ordinarySource = nil;
    _boundaryCancelledOperate = nil;
    _ordinaryStep = NO;
    _recoveryOpportunity = NO;
    _observedProgress = NO;
    _externalOriginTrusted = NO;
    _verificationEpisodeID = nil;
    _protectedScene = nil;
    _finishedBeforeProtectedExecution = nil;
    _retainingPreparationRecovery=NO;_preparationRecoveryEpisodeID=nil;
    _ordinaryRecoveryOperate=nil;
    _preparationEscalationKey=nil;
    [_readiness interrupt];
    [_outcomes interrupt];
    [_model discardLatestOperate];
}

- (void)clearCandidatePreference
{
    _candidateNodes = nil; _candidateChoices = nil; _candidateActivity = nil; _candidateRejections = nil; _candidatePreview = nil;
    _candidateRejectionSamples = nil; _candidateRejectedCount = 0; _candidateObservation = nil;
    _candidatePreviewCount = 0; _candidatePreviewDuration = 0;
}

- (void)finishStep
{
    if(!_ordinaryStep) [self interrupt];
    [self recordOutcomes];
}

- (void)recordOutcomes
{
    for(NSDictionary *fields in [_outcomes drainEvents])
    {
        if([fields[@"stage"] isEqual:@"observed_progress"] && !_model.observedPlanning)
        {
            _observedProgress = YES;
            [_preparation noteConfirmedProgress];
            _retainingPreparationRecovery=NO;_preparationRecoveryEpisodeID=nil;
        }
        [_log recordEventType:@"exploration_outcome" fields:fields];
    }
}


@end
