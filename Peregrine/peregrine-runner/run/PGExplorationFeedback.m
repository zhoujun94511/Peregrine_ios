#import "PGExplorationFeedback.h"
#import "PGActionOutcomeMemory.h"
#import "PGModel.h"
#import "PGVisualAttemptGuard.h"
#import "PGBlockRecovery.h"
#import "PGOverlayGate.h"
#import "PGExecutionReceipt.h"
#import "PGRecoveryLedger.h"
#import "PGTreeIntegrity.h"
#import "PGPreparationBudget.h"
#import "PGElementQuery.h"
#import "PGActionSafety.h"
#import <math.h>

static const NSUInteger PGVisualRepeatLimit = 8;
static const NSUInteger PGVisualHistoryLimit = 128;
static const NSUInteger PGCandidateRejectionSampleLimit = 8;
static const NSUInteger PGCanvasStagnantClickThreshold = 8;
static const NSUInteger PGCanvasStagnantEscapeStride = 2;
static const NSUInteger PGCanvasDeadlockEscapeThreshold = 6;      // 4 local drags + 2 corner/blind chrome taps
static const NSUInteger PGCanvasDeadlockMaxRestarts = 3;          // hard cap per run so restart loops cannot happen
static const NSTimeInterval PGCanvasDeadlockRestartCooldown = 120.0;

@implementation PGExplorationFeedback
{
    PGModel *_model;
    PGEventLog *_log;
    PGActionOutcomeMemory *_outcomes;
    PGTargetReadiness *_readiness;
    PGVisualAttemptGuard *_visualAttempts;
    PGPreparationBudget *_preparation;
    NSTimeInterval (^_clock)(void);
    NSString *_preparationCancelReason;
    NSString *_ordinarySource;
    PGOperate *_boundaryCancelledOperate;
    BOOL _ordinaryStep;
    BOOL _recoveryOpportunity;
    BOOL _observedProgress;
    BOOL _externalOriginTrusted;
    NSString *_verificationEpisodeID;
    NSString *_ordinaryPlanningEpisodeID;
    NSString *_ordinaryPlanningExecutionID;
    NSString *_ordinaryPlanningObservationID;
    NSString *_protectedScene;
    NSString *_finishedBeforeProtectedExecution;
    BOOL _retainingPreparationRecovery;
    PGOperate *_ordinaryRecoveryOperate;
    NSString *_preparationRecoveryEpisodeID;
    NSString *_preparationEscalationKey;
    NSArray<PGElementNode *> *_candidateNodes;
    NSArray<PGElementNode *> *_candidateChoices;
    NSString *_candidateActivity;
    NSMapTable<PGElementNode *, NSDictionary *> *_candidateRejections;
    NSMutableArray<NSDictionary *> *_candidateRejectionSamples;
    NSUInteger _candidateRejectedCount;
    NSDictionary *_candidateObservation;
    PGTargetReadiness *_candidatePreview;
    NSUInteger _candidatePreviewCount;
    NSTimeInterval _candidatePreviewDuration;
    BOOL _visualContinuityActive;
    NSString *_visualSource;
    uint64_t _canvasStagnantFingerprint;
    NSUInteger _canvasStagnantClicks;
    NSUInteger _canvasStagnantEscapes;
    NSMutableOrderedSet<NSNumber *> *_canvasRecentFingerprints;
    NSUInteger _canvasGateMisses;
    NSUInteger _canvasDeadlockRestarts;
    NSTimeInterval _canvasLastDeadlockRestartAt;
    NSMutableOrderedSet<NSString *> *_visualRegions;
    NSMutableOrderedSet<NSString *> *_visualReceipts;
    NSUInteger _visualRepeatedAttempts, _visualDiversionStage;
    PGOperate *_visualDiversion;
    PGOperate *_visualReadyOperate;
    NSString *_visualVerificationEpisodeID;
    PGOperate *_executionReadyOperate;
    NSMutableOrderedSet<NSString *> *_executionReceipts;
    NSMutableDictionary<NSString *, NSNumber *> *_bindingTransportReobservations;
}

- (instancetype)initWithModel:(PGModel *)model log:(PGEventLog *)log
{
    return [self initWithModel:model log:log clock:^NSTimeInterval { return NSProcessInfo.processInfo.systemUptime; }];
}

- (instancetype)initWithModel:(PGModel *)model log:(PGEventLog *)log clock:(NSTimeInterval (^)(void))clock
{
    self = [super init];
    if(self != nil)
    {
        _model = model;
        _log = log;
        _outcomes = [[PGActionOutcomeMemory alloc] initWithCapacity:128 clock:clock];
        _readiness = [PGTargetReadiness new];
        _visualAttempts = [PGVisualAttemptGuard new];
        _clock = [clock copy];
        model.planningClock=clock;
        _preparation = [[PGPreparationBudget alloc] initWithClock:clock];
        _bindingTransportReobservations = [NSMutableDictionary dictionary];
        __weak PGExplorationFeedback *weakSelf = self;
        model.planningEventHandler=^(NSDictionary *fields) {
            PGExplorationFeedback *feedback=weakSelf;
            if(feedback==nil) return;
            [feedback->_log recordEventType:@"exploration_planning" fields:fields];
            if([fields[@"stage"] isEqual:@"outcome"] && [@[@"navigation",@"value_changed"] containsObject:fields[@"result"]])
            {
                feedback->_observedProgress=YES;[feedback->_preparation noteConfirmedProgress];
                feedback->_retainingPreparationRecovery=NO;feedback->_preparationRecoveryEpisodeID=nil;
            }
        };
        model.selector.nodeEligibility = ^BOOL(PGElementNode *node) {
            PGExplorationFeedback *feedback = weakSelf;
            return feedback == nil || (![feedback->_outcomes shouldAvoidNode:node] && ![feedback->_preparation shouldAvoidNode:node]);
        };
        model.selector.nodeDiscoveryEligibility = ^BOOL(PGElementNode *node) { return YES; };
        model.selector.nodePreparationRejection = ^NSString *(PGElementNode *node, NSString *act) {
            PGExplorationFeedback *feedback = weakSelf;
            if(feedback == nil || feedback->_candidateNodes == nil) return nil;
            NSDictionary *details = [feedback->_candidateRejections objectForKey:node];
            if(details == nil)
            {
                if(feedback->_candidatePreviewCount >= 64) return nil; // Unknown, not a rejection or permission.
                NSTimeInterval started = NSProcessInfo.processInfo.systemUptime;
                details = [feedback->_candidatePreview preparationRejectionDetailsForNode:node nodes:feedback->_candidateNodes activity:feedback->_candidateActivity] ?: @{};
                feedback->_candidatePreviewCount++;
                feedback->_candidatePreviewDuration += NSProcessInfo.processInfo.systemUptime - started;
                [feedback->_candidateRejections setObject:details forKey:node];
                if([details[@"reason"] length])
                {
                    feedback->_candidateRejectedCount++;
                    if(feedback->_candidateRejectionSamples.count < PGCandidateRejectionSampleLimit)
                        [feedback->_candidateRejectionSamples addObject:details];
                }
            }
            NSString *reason = details[@"reason"];
            return reason.length ? reason : nil;
        };
        model.selector.preparationContextAvailable = ^BOOL {
            PGExplorationFeedback *feedback = weakSelf;
            return feedback != nil && feedback->_candidateNodes != nil;
        };
        model.selector.preparationPreferenceHandler = ^(NSDictionary *fields) {
            PGExplorationFeedback *feedback = weakSelf;
            if(feedback != nil && feedback->_candidateNodes != nil)
            {
                NSMutableDictionary *row = [fields mutableCopy];
                row[@"observation_preview_count"] = @(feedback->_candidatePreviewCount);
                row[@"observation_preview_ms"] = @(feedback->_candidatePreviewDuration * 1000);
                [row addEntriesFromDictionary:feedback->_candidateObservation];
                // reason_counts belongs to this selector pool. These cached
                // samples describe all previews in the current observation.
                row[@"rejection_samples_scope"] = @"current_observation_preview";
                row[@"rejection_samples"] = [feedback->_candidateRejectionSamples copy];
                row[@"rejection_sample_limit"] = @(PGCandidateRejectionSampleLimit);
                row[@"rejection_samples_omitted"] = @(feedback->_candidateRejectedCount - feedback->_candidateRejectionSamples.count);
                [feedback->_log recordEventType:@"candidate_preparation" fields:row];
            }
        };
        _readiness.eventHandler = ^(NSDictionary *fields) {
            PGExplorationFeedback *feedback = weakSelf;
            if(feedback != nil)
            {
                if([fields[@"phase"] isEqual:@"cancelled"]) feedback->_preparationCancelReason = fields[@"reason"];
                [feedback->_log recordEventType:@"target_readiness" fields:fields];
            }
        };
        _preparation.eventHandler = ^(NSDictionary *fields) {
            PGExplorationFeedback *feedback = weakSelf;
            if(feedback != nil) [feedback->_log recordEventType:@"preparation_budget" fields:fields];
        };
    }
    return self;
}

- (PGOperate *)pendingOperate { return _readiness.pendingOperate; }
- (void)beginStep
{
    _ordinaryStep=NO;_visualReadyOperate=nil;_executionReadyOperate=nil;
    // Player delivers synchronously in the issuing step. Retaining the failed
    // preparation budget must not extend that operation's receipt window.
    _ordinaryRecoveryOperate=nil;
}

- (void)observeScreen:(PGStepScreen *)screen
{
    [self clearCandidatePreference];
    if(_ordinaryPlanningEpisodeID.length)
    {
        NSDictionary *finished=_log.recovery.lastFinishedEpisode;
        BOOL matched=[finished[@"episode_id"] isEqual:_ordinaryPlanningEpisodeID];
        BOOL same=matched ||
            [_log.recovery.currentEpisode[@"episode_id"] isEqual:_ordinaryPlanningEpisodeID];
        BOOL concluded=[@[@"recovered",@"not_recovered"] containsObject:finished[@"result"] ?: @""];
        // An expired/failed episode ends attribution too. A first late page
        // observation must not leave the old input pending for a later replay
        // or post-budget capture to manufacture a confirmed navigation.
        if(!same || (matched && (!concluded || ![self consumePlanningRecoveryObservation:screen]))) [_model interruptPlanning];
        else if(matched) [_model notePlanningBackVerification:finished[@"result"] ?: @"unknown" executionID:_ordinaryPlanningExecutionID];
        _ordinaryPlanningEpisodeID=nil;_ordinaryPlanningExecutionID=nil;
    }
    if(_verificationEpisodeID.length > 0)
    {
        NSDictionary *finished = _log.recovery.lastFinishedEpisode;
        BOOL confirmed = !_log.recovery.active &&
            [finished[@"episode_id"] isEqual:_verificationEpisodeID] &&
            [finished[@"trigger"] isEqual:@"protected_exit"] && [finished[@"result"] isEqual:@"recovered"];
        if(!confirmed) [self interrupt];
        _verificationEpisodeID = nil;
    }
    _ordinaryStep = YES;
    BOOL fresh = screen.usePoints && !screen.hierarchyUnread && !screen.outside && screen.nodes.count > 0 &&
        (screen.treeIntegrity == nil || screen.treeIntegrity.isValid) &&
        ([screen.source isEqual:@"stub"] || ([screen.source isEqual:@"snapshot"] && screen.hierarchyInspected));
    if(fresh)
    {
        _candidateNodes = screen.nodes;
        _candidateChoices = screen.explorationNodes;
        _candidateActivity = [screen.activity copy];
        _candidateRejections = [NSMapTable strongToStrongObjectsMapTable];
        _candidateRejectionSamples = [NSMutableArray array];
        _candidateObservation = @{@"observation_id": screen.observationID ?: @"", @"source": screen.source ?: @"",
            @"capture_started_at": @(isfinite(screen.captureStartedAt) ? screen.captureStartedAt : 0)};
        _candidatePreview = [PGTargetReadiness new];
    }
    BOOL readable = screen.usePoints && !screen.hierarchyUnread && !screen.outside;
    NSString *source = screen.source ?: @"";
    BOOL sourceChanged = _ordinarySource != nil && ![_ordinarySource isEqual:source];
    _ordinarySource = [source copy];
    BOOL ordinaryUnknown=source.length && !screen.outside &&
        (screen.treeIntegrity==nil || screen.treeIntegrity.isValid) && (!readable || screen.nodes.count==0);
    BOOL pageChanged = ordinaryUnknown ? [_preparation observeUnknownSource:source] :
        [_preparation observeNodes:screen.nodes activity:screen.activity source:screen.source readable:readable
            allowsBoundCenter:fresh && [screen.source isEqual:@"snapshot"]];
    if(sourceChanged || (pageChanged && _readiness.pendingOperate != nil))
    {
        _boundaryCancelledOperate = _readiness.pendingOperate;
        if(_boundaryCancelledOperate != nil)
        {
            // No input took place while this readiness plan was waiting. A
            // moving candidate scope must not restart that wait indefinitely.
            // observeNodes already released the old target, so the new scope
            // receives no stale cooldown or permanent ban.
            [_preparation cancelOperate:_boundaryCancelledOperate reason:sourceChanged ? @"preparation_source_changed" : @"candidate_scope_changed"];
            [_model cancelUninjectedOperate:_boundaryCancelledOperate];
        }
        else [_model discardLatestOperate];
        [_readiness interrupt];
        [_outcomes interrupt];
        _recoveryOpportunity = _preparation.exhaustionIssued;
        _observedProgress = NO;
    }
    if(sourceChanged) [_model interruptPlanning];
    // Every Runner source uses receipt-based planning, including a run whose
    // first admitted frame has only pixels. Empty here means unknown, never a
    // legacy choose-to-create-graph observation.
    if(source.length) [_model observePlanningNodes:fresh ? screen.explorationNodes : @[] activity:screen.activity];
    else if(!fresh) [_model interruptPlanning]; // Legacy source-less callers retain their existing feedback contract.
    PGOperate *waiting = _readiness.pendingOperate;
    if(waiting != nil && [_model shouldReplanUnattributedOperate:waiting])
    {
        // Local target stability does not preserve a lost semantic origin.
        // Rechoose across identity loss/recovery without turning an old plan
        // into a visual attempt or charging a new page for an earlier fallback.
        // Keep the same finite budget so uncertainty cannot renew waits.
        _boundaryCancelledOperate=waiting;
        [_preparation cancelOperate:waiting reason:@"planning_origin_unavailable"];
        [_model cancelUninjectedOperate:waiting];
        [_readiness interrupt];
        [_outcomes interrupt];
        _recoveryOpportunity=_preparation.exhaustionIssued;
        _observedProgress=NO;
    }
    BOOL visual = _model.planningState==nil && source.length && !screen.outside &&
        (screen.treeIntegrity==nil || screen.treeIntegrity.isValid);
    if(!visual || (_visualSource!=nil && ![_visualSource isEqual:source])) [self resetVisualContinuity];
    if(visual)
    {
        _visualContinuityActive=YES;_visualSource=[source copy];
        if(_visualRegions==nil) _visualRegions=[NSMutableOrderedSet new];
        if(_visualReceipts==nil) _visualReceipts=[NSMutableOrderedSet new];
        _visualVerificationEpisodeID=nil;
    }
    _outcomes.planningOutcome=_model.planningOutcome;
    NSDictionary *finishedRecovery = _log.recovery.lastFinishedEpisode;
    if(_retainingPreparationRecovery && _preparationRecoveryEpisodeID.length > 0 &&
       [finishedRecovery[@"episode_id"] isEqual:_preparationRecoveryEpisodeID] &&
       [finishedRecovery[@"result"] isEqual:@"recovered"])
    {
        [_preparation noteConfirmedProgress];
        _retainingPreparationRecovery=NO;_preparationRecoveryEpisodeID=nil;
    }
    // Pixel regions alone cannot establish semantic progress. Keep execution
    // outcomes unknown until a readable semantic observation exists.
    [_outcomes observeNodes:screen.nodes activity:screen.activity ?: (fresh ? @"#admitted-foreground" : nil)
        readable:screen.usePoints && !screen.hierarchyUnread && !screen.outside && !_visualContinuityActive];
    [self recordOutcomes];
}

- (void)observeProtectedDecision:(PGOverlayDecision *)decision
{
    if(decision.action == PGOverlayActionNone) return;
    [self resetVisualContinuity];
    [self clearCandidatePreference];
    [_model interruptPlanning];
    _ordinaryPlanningEpisodeID=nil;_ordinaryPlanningExecutionID=nil;
    if(decision.action != PGOverlayActionOperate || decision.outcomeScene.length == 0)
    {
        [self interrupt];
        return;
    }
    _ordinaryStep = YES; // A known protected observation may retain one origin.
    _recoveryOpportunity = NO;
    _observedProgress = NO;
    [_preparation interrupt];
    _ordinarySource = nil;
    [_readiness interrupt];
    [_model discardLatestOperate]; // No protected page edge or reward.
    [_outcomes observeProtectedScene:decision.outcomeScene];
    _protectedScene = [decision.outcomeScene copy];
    if(decision.operate.act.length > 0 && ![decision.operate.act.uppercaseString isEqual:@"WAIT"])
        _finishedBeforeProtectedExecution = [_log.recovery.lastFinishedEpisode[@"episode_id"] copy];
    [self recordOutcomes];
}

- (void)noteProtectedExecution:(PGOperate *)operate result:(PGOperateResult)result
{
    NSString *act = operate.act.uppercaseString;
    if(result != PGOperateResultSuccess ||
       [@[@"RESTART", @"START", @"TERMINATE", @"HOME", @"SCHEMA"] containsObject:act ?: @""])
    {
        [self interrupt];
        return;
    }
    // Bind when the dedicated command returns, before any ordinary-looking
    // read. The episode may expire while the Gate still holds the page.
    NSDictionary *episode = _log.recovery.currentEpisode;
    NSDictionary *finished = _log.recovery.lastFinishedEpisode;
    if(episode == nil && finished[@"episode_id"] != nil &&
       ![finished[@"episode_id"] isEqual:_finishedBeforeProtectedExecution])
    {
        // Even a returned command can outlive the original budget. Never let
        // a terminal episode bypass binding simply because no active ID remains.
        [self interrupt];
        return;
    }
    if([episode[@"trigger"] isEqual:@"protected_exit"] &&
       [episode[@"origin_scene"] isEqual:_protectedScene] && _log.recovery.awaitingObservation)
    {
        NSString *identifier = episode[@"episode_id"];
        if(_verificationEpisodeID != nil && ![_verificationEpisodeID isEqual:identifier]) [self interrupt];
        else _verificationEpisodeID = [identifier copy];
    }
    else if(episode != nil && ![_protectedScene isEqual:@"external_process"]) [self interrupt];
}

- (PGOperate *)recoveryForSignature:(NSString *)signature guard:(PGBlockRecovery *)guard allowsRestart:(BOOL)allowsRestart
{
    if(_observedProgress) [guard noteProgress];
    _observedProgress = NO;
    BOOL opportunity = _readiness.pendingOperate == nil && _preparation.hasFailures && !_preparation.exhaustionIssued &&
        _candidateChoices != nil && [_model.selector hasPreparationOpportunityForNodes:_candidateChoices activity:_candidateActivity];
    if(_readiness.pendingOperate == nil && [_preparation consumeExhaustionWithPreparationOpportunity:opportunity])
    {
        _recoveryOpportunity = NO;
        PGOperate *back = [PGOperate new]; back.act = @"BACK"; back.actionID = @"BACK";
        back.recoverySource = @"preparation_budget";
        return back;
    }
    BOOL advance = _recoveryOpportunity && _readiness.pendingOperate == nil;
    if(advance) _recoveryOpportunity = NO;
    // This is an escalation token for a continuous failed preparation episode,
    // not page identity. Animation cannot repeatedly reset its finite ladder.
    if(!_preparation.hasFailures) _preparationEscalationKey=nil;
    BOOL retained = _preparation.hasFailures && _preparation.exhaustionIssued;
    // The admitted semantic planner now owns ordinary no-growth across pages.
    // Its frontier must not be preempted by the legacy same-page streak.
    // Preparation exhaustion and pixel/unknown sources retain their ladders.
    if((_model.planningState != nil || _visualContinuityActive) && !retained) return nil;
    if(retained && _preparationEscalationKey==nil)
        _preparationEscalationKey=[@"preparation:" stringByAppendingString:NSUUID.UUID.UUIDString];
    NSString *ordinaryIdentity=_model.planningState.pageKey ?: signature;
    PGOperate *recovery=[guard noteSignature:retained ? _preparationEscalationKey : ordinaryIdentity
                              allowsRestart:allowsRestart advance:advance];
    if(retained && recovery.act.length)
        [_log recordEventType:@"preparation_budget" fields:@{@"stage":@"escalation",@"advance_source":@"retained_episode",
            @"recovery":recovery.act,@"reason":@"no_confirmed_progress"}];
    return recovery;
}

- (PGTargetReadinessStatus)prepareOperate:(PGOperate *)operate screen:(PGStepScreen *)screen
{
    _executionReadyOperate=nil;
    _visualReadyOperate=_visualContinuityActive ? operate : nil;
    if(operate != nil && operate == _boundaryCancelledOperate)
    {
        _visualReadyOperate=nil;
        _boundaryCancelledOperate = nil;
        return PGTargetReadinessCancelled;
    }
    if(!screen.usePoints && _readiness.pendingOperate != nil)
    {
        [self interrupt];
        return PGTargetReadinessCancelled;
    }
    if([_preparation shouldHoldFallback:operate candidateNodes:screen.explorationNodes])
    {
        _visualReadyOperate=nil;
        [_model discardLatestOperate];
        _recoveryOpportunity = NO;
        return PGTargetReadinessWait;
    }
    if(operate.act.length == 0) _recoveryOpportunity = YES; // No candidate is also an ordinary opportunity.
    if(![PGTargetReadiness supportsOperate:operate] || !screen.usePoints)
    { _executionReadyOperate=operate;return PGTargetReadinessReady; }
    [_preparation beginOperate:operate nodes:screen.nodes];
    _preparationCancelReason = nil;
    PGTargetReadinessStatus status = [_readiness prepareOperate:operate sourceNodes:screen.nodes observedNodes:screen.nodes
        activity:screen.activity readable:!screen.hierarchyUnread && !screen.outside
        now:_clock()];
    if(status!=PGTargetReadinessReady) _visualReadyOperate=nil;
    else _executionReadyOperate=operate;
    if(status == PGTargetReadinessCancelled)
    {
        [_preparation cancelOperate:operate reason:_preparationCancelReason ?: @"unknown"];
        [_model cancelUninjectedOperate:operate];
        [_outcomes interrupt];
        // After the single preparation escape, continued failed observations
        // must reach the existing finite recovery ladder, not an infinite wait
        // or a freshly rearmed preparation BACK on the unchanged page.
        _recoveryOpportunity = _preparation.exhaustionIssued;
    }
    return status;
}

- (PGOperate *)guardVisualOperate:(PGOperate *)operate screen:(PGStepScreen *)screen signature:(NSString *)signature
{
    if(_visualContinuityActive)
    {
        if(_readiness.pendingOperate!=nil) return operate;
        if(_visualDiversion==nil && _visualRepeatedAttempts<PGVisualRepeatLimit)
        {
            PGOperate *canvasEscape = [self canvasStagnationEscapeForOperate:operate screen:screen];
            return canvasEscape ?: operate;
        }
        // A proposed click was not attempted. Roll it back, rather than
        // permanently blacklisting a region that may still contain new work.
        [_model cancelUninjectedOperate:operate];
        [_outcomes interrupt];
        if(_visualDiversion==nil)
        {
            _visualDiversion=[PGOperate new];
            _visualDiversion.act=@[@"SWIPE_UP",@"SWIPE_DOWN",@"BACK"][_visualDiversionStage];
            _visualDiversion.recoverySource=@"visual_uncertainty";
            [_log recordEventType:@"visual_exploration" fields:@{@"phase":@"diversion_requested",
                @"basis":@"repeated_input_regions_not_page_identity",@"attempts":@(_visualRepeatedAttempts),
                @"recovery":_visualDiversion.act,@"retained_regions":@(_visualRegions.count)}];
            [_log recordEventType:@"repeated_action" fields:@{@"reason":@"visual_input_uncertainty",
                @"count":@(_visualRepeatedAttempts),@"recovery":_visualDiversion.act}];
        }
        return _visualDiversion;
    }
    if(screen.usePoints || _readiness.pendingOperate != nil ||
       ![_visualAttempts shouldBackBeforeOperate:operate page:signature fingerprint:screen.fingerprint])
    {
        PGOperate *canvasEscape = [self canvasStagnationEscapeForOperate:operate screen:screen];
        return canvasEscape ?: operate;
    }
    [_log recordEventType:@"repeated_action" fields:@{
        @"reason": @"visual_attempt_budget", @"count": @(_visualAttempts.attemptCount),
        @"recovery": @"BACK", @"act": operate.act ?: @"", @"page_signature": signature ?: @""
    }];
    [_model blacklistLastAction];
    [_model discardLatestOperate];
    [_outcomes interrupt];
    PGOperate *back = [PGOperate new]; back.act = @"BACK"; back.actionID = @"BACK";
    return back;
}

- (nullable PGOperate *)canvasStagnationEscapeForOperate:(PGOperate *)operate screen:(PGStepScreen *)screen
{
    // Generic pure-canvas anti-stagnation: when screenshot/pixelFallback clicks
    // fail to change the visual fingerprint for >= 16 consecutive steps (e.g.
    // match-3 boards or static canvas grids where single taps have no effect),
    // interleave short local tile-swap DRAGs and periodic top-corner chrome taps.
    if(screen.usePoints || !screen.pixelFallback || screen.fingerprint == 0 ||
       _readiness.pendingOperate != nil)
    {
        if(screen.pixelFallback && ++_canvasGateMisses % 50 == 1)
            [_log recordEventType:@"canvas_stagnation_gate" fields:@{
                @"use_points": @(screen.usePoints), @"fingerprint_zero": @(screen.fingerprint == 0),
                @"pending_operate": @(_readiness.pendingOperate != nil), @"act_empty": @(operate.act.length == 0),
                @"clicks": @(_canvasStagnantClicks)}];
        _canvasStagnantFingerprint = 0;
        _canvasStagnantClicks = 0;
        _canvasStagnantEscapes = 0;
        [_canvasRecentFingerprints removeAllObjects];
        return nil;
    }
    if(_canvasRecentFingerprints == nil) _canvasRecentFingerprints = [NSMutableOrderedSet orderedSet];
    if(screen.fingerprint != _canvasStagnantFingerprint)
    {
        // Animated boards flip between a few near-identical frames; returning to a recently seen frame is
        // not progress, so keep counting instead of restarting from zero every flip.
        BOOL recentlySeen = [_canvasRecentFingerprints containsObject:@(screen.fingerprint)];
        _canvasStagnantFingerprint = screen.fingerprint;
        if(!recentlySeen)
        {
            _canvasStagnantClicks = 0;
            _canvasStagnantEscapes = 0;
            [_canvasRecentFingerprints removeAllObjects];
        }
        [_canvasRecentFingerprints addObject:@(screen.fingerprint)];
        while(_canvasRecentFingerprints.count > 8) [_canvasRecentFingerprints removeObjectAtIndex:0];
    }
    NSString *act = operate.act.uppercaseString ?: @"";
    BOOL isStagnantGesture = act.length == 0 || [act isEqualToString:@"CLICK"] || [act isEqualToString:@"CLICK_TEXT"] ||
        [act isEqualToString:@"CLICK_ID"] || [act isEqualToString:@"DOUBLE_TAP"] ||
        [act isEqualToString:@"LONG_PRESS"] || [act hasPrefix:@"SWIPE"];
    if(!isStagnantGesture)
        return nil;
    _canvasStagnantClicks += 1;
    if(_canvasStagnantClicks < PGCanvasStagnantClickThreshold ||
       ((_canvasStagnantClicks - PGCanvasStagnantClickThreshold) % PGCanvasStagnantEscapeStride) != 0)
        return nil;

    CGFloat W = screen.screenSize.width;
    CGFloat H = screen.screenSize.height;
    if(W < 100.0 || H < 100.0) return nil;

    NSUInteger escapeIdx = _canvasStagnantEscapes;
    // Deadlock circuit-breaker: after 6 board drags + 3 corner/blind chrome taps on the same stagnant
    // canvas fingerprint set with zero progress (e.g. un-dismissible playable ads or game paywall shops),
    // issue one bounded, cooldown-gated RESTART instead of burning the rest of the run in place.
    if(self.allowsCanvasRestart &&
       escapeIdx >= PGCanvasDeadlockEscapeThreshold &&
       _canvasDeadlockRestarts < PGCanvasDeadlockMaxRestarts)
    {
        NSTimeInterval now = _clock();
        if(_canvasLastDeadlockRestartAt <= 0.0 || (now - _canvasLastDeadlockRestartAt) >= PGCanvasDeadlockRestartCooldown)
        {
            _canvasDeadlockRestarts += 1;
            _canvasLastDeadlockRestartAt = now;
            NSUInteger stagnantClicks = _canvasStagnantClicks;
            _canvasStagnantFingerprint = 0;
            _canvasStagnantClicks = 0;
            _canvasStagnantEscapes = 0;
            [_canvasRecentFingerprints removeAllObjects];
            PGOperate *restart = [PGOperate new];
            restart.act = @"RESTART";
            restart.name = @"canvas-deadlock-restart";
            restart.recoverySource = @"canvas_stagnation_restart";
            restart.restartSource = @"canvas_stagnation_restart";
            [_model cancelUninjectedOperate:operate];
            [_outcomes interrupt];
            [_log recordEventType:@"visual_exploration" fields:@{
                @"phase": @"canvas_stagnation_escape",
                @"recovery": @"RESTART",
                @"recovery_source": @"canvas_stagnation_restart",
                @"stagnant_clicks": @(stagnantClicks),
                @"escape_index": @(escapeIdx + 1),
                @"deadlock_restarts": @(_canvasDeadlockRestarts)
            }];
            return restart;
        }
    }
    NSUInteger phase = escapeIdx % 3;
    _canvasStagnantEscapes += 1;

    PGOperate *escape = nil;
    if(phase == 2)
    {
        NSUInteger chromeTurn = escapeIdx / 3;
        NSMutableArray<NSDictionary *> *cornerCandidates = [NSMutableArray array];
        NSMutableArray<NSArray<NSNumber *> *> *unsafeRects = [NSMutableArray array];
        if(screen.nodes.count > 0 && screen.pixelSize.width > 1.0 && screen.pixelSize.height > 1.0)
        {
            CGFloat sx = W / screen.pixelSize.width;
            CGFloat sy = H / screen.pixelSize.height;
            for(PGElementNode *node in [PGElementNode flattenedNodes:screen.nodes])
            {
                if(!node.visible) continue;
                CGFloat nw = node.rect.width * sx;
                CGFloat nh = node.rect.height * sy;
                CGFloat nx = node.rect.left * sx;
                CGFloat ny = node.rect.top * sy;
                NSString *ident = (node.identifier ?: @"").lowercaseString;
                BOOL unsafe = [ident containsString:@"ad_badge"] || [ident containsString:@"purchase"] ||
                    [ident containsString:@"destructive"] ||
                    [PGActionSafety nodeIsPurchase:node] || [PGActionSafety nodeIsDestructive:node] ||
                    [PGActionSafety nodeIsMembershipEntry:node] || [PGActionSafety nodeIsExternalRisk:node];
                if(unsafe)
                {
                    [unsafeRects addObject:@[@(nx), @(ny), @(nw), @(nh)]];
                    continue;
                }
                if(!node.clickable) continue;
                CGFloat cx = nx + nw * 0.5;
                if(nw >= 12.0 && nw <= 104.0 && nh >= 12.0 && nh <= 88.0 &&
                   ny >= 20.0 && (ny + nh) <= H * 0.22 &&
                   (cx <= W * 0.25 || cx >= W * 0.75))
                {
                    BOOL isCloseHint = [ident containsString:@"close"] || [ident containsString:@"skip"] ||
                        [ident containsString:@"back"];
                    CGFloat edgeDist = MIN(cx, W - cx);
                    [cornerCandidates addObject:@{
                        @"priority": @(isCloseHint ? 0 : 1),
                        @"edge": @(edgeDist),
                        @"rect": @[@(nx), @(ny), @(nw), @(nh)],
                        @"name": node.label.length > 0 ? node.label : (node.identifier ?: @"top-corner-chrome")
                    }];
                }
            }
            [cornerCandidates sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
                NSComparisonResult p = [a[@"priority"] compare:b[@"priority"]];
                if(p != NSOrderedSame) return p;
                return [a[@"edge"] compare:b[@"edge"]];
            }];
        }
        // Append blind top-right and top-left corner probes (for playable ads / game shops whose X or >|
        // was not segmented as a node), skipping any spot overlapping a known unsafe control.
        CGFloat probeY = MIN(MAX(64.0, H * 0.08), H * 0.14);
        NSArray<NSArray<NSNumber *> *> *blindSpots = @[@[@(W - 30.0), @(probeY)], @[@(30.0), @(probeY)]];
        for(NSArray<NSNumber *> *pt in blindSpots)
        {
            CGFloat px = pt[0].doubleValue;
            CGFloat py = pt[1].doubleValue;
            BOOL blocked = NO;
            for(NSArray<NSNumber *> *ur in unsafeRects)
            {
                CGFloat ux = ur[0].doubleValue - 8.0, uy = ur[1].doubleValue - 8.0;
                CGFloat uw = ur[2].doubleValue + 16.0, uh = ur[3].doubleValue + 16.0;
                if(px >= ux && px <= ux + uw && py >= uy && py <= uy + uh) { blocked = YES; break; }
            }
            if(!blocked)
            {
                [cornerCandidates addObject:@{
                    @"priority": @2,
                    @"edge": @30.0,
                    @"rect": @[@(px - 16.0), @(py - 16.0), @32.0, @32.0],
                    @"name": @"top-corner-probe"
                }];
            }
        }
        if(cornerCandidates.count > 0)
        {
            NSDictionary *pick = cornerCandidates[chromeTurn % cornerCandidates.count];
            NSArray<NSNumber *> *r = pick[@"rect"];
            escape = [PGOperate new];
            escape.act = @"CLICK";
            escape.rect = (PGElementRect){
                (NSInteger)llround(r[0].doubleValue),
                (NSInteger)llround(r[1].doubleValue),
                MAX(1, (NSInteger)llround(r[2].doubleValue)),
                MAX(1, (NSInteger)llround(r[3].doubleValue))
            };
            escape.name = pick[@"name"];
            escape.recoverySource = @"canvas_stagnation_chrome";
        }
    }
    if(escape == nil)
    {
        // Board-like candidates (one big region covering a tile grid) must be probed over their whole area:
        // a single fixed start tile only ever tries 4 swaps, which may all be dead moves. Walk a low-discrepancy
        // sequence of start points and swipe lengths around one tile pitch so a valid swap is eventually hit.
        NSUInteger k = _canvasStagnantEscapes - 1;
        CGFloat rw = (CGFloat)operate.rect.width, rh = (CGFloat)operate.rect.height;
        CGFloat left = (CGFloat)operate.rect.left, top = (CGFloat)operate.rect.top;
        BOOL boardLike = rw >= 150.0 && rh >= 150.0;
        CGFloat cx = rw > 0 ? left + rw * 0.5 : W * 0.5;
        CGFloat cy = rh > 0 ? top + rh * 0.5 : H * 0.5;
        if(boardLike)
        {
            double fx = fmod(0.5 + (double)k * 0.6180339887, 1.0);
            double fy = fmod(0.5 + (double)k * 0.3819660113, 1.0);
            cx = left + rw * (0.08 + 0.84 * fx);
            cy = top + rh * (0.08 + 0.84 * fy);
        }
        static const CGFloat kSteps[3] = {52.0, 44.0, 64.0};
        CGFloat step = boardLike ? kSteps[(k / 4) % 3]
                                 : MIN(MAX(MAX(rw, rh) * 1.15, 48.0), 88.0);
        static const CGFloat kDirs[4][2] = {{1.0, 0.0}, {0.0, 1.0}, {-1.0, 0.0}, {0.0, -1.0}};
        CGFloat dx = kDirs[k % 4][0] * step;
        CGFloat dy = kDirs[k % 4][1] * step;
        CGFloat sx = MIN(MAX(cx, 20.0), W - 20.0);
        CGFloat sy = MIN(MAX(cy, 80.0), H - 60.0);
        CGFloat ex = MIN(MAX(sx + dx, 20.0), W - 20.0);
        CGFloat ey = MIN(MAX(sy + dy, 80.0), H - 60.0);
        escape = [PGOperate new];
        escape.act = @"DRAG";
        escape.path = @[@{@"x": @(sx), @"y": @(sy)}, @{@"x": @(ex), @"y": @(ey)}];
        escape.name = @"canvas-local-drag";
        escape.recoverySource = @"canvas_stagnation_drag";
    }
    [_model cancelUninjectedOperate:operate];
    [_outcomes interrupt];
    [_log recordEventType:@"visual_exploration" fields:@{
        @"phase": @"canvas_stagnation_escape",
        @"recovery": escape.act ?: @"",
        @"recovery_source": escape.recoverySource ?: @"",
        @"stagnant_clicks": @(_canvasStagnantClicks),
        @"escape_index": @(_canvasStagnantEscapes)
    }];
    return escape;
}

- (void)resetVisualContinuity
{
    _visualContinuityActive=NO;_visualSource=nil;_visualRegions=nil;_visualReceipts=nil;
    _visualRepeatedAttempts=0;_visualDiversionStage=0;_visualDiversion=nil;_visualReadyOperate=nil;_visualVerificationEpisodeID=nil;
    // Canvas stagnation counters deliberately survive interrupts/overlay decisions: a board that keeps
    // swallowing taps must still accumulate toward the escape. Only a genuinely new screen resets them.
}

- (NSString *)visualRegionForOperate:(PGOperate *)operate screen:(PGStepScreen *)screen
{
    NSString *act=operate.act.uppercaseString ?: @"";
    NSString *region=nil;
    if([@[@"CLICK",@"DOUBLE_TAP",@"LONG_PRESS",@"TYPE"] containsObject:act])
    {
        double width=screen.screenSize.width,height=screen.screenSize.height;
        double x=(double)operate.rect.left+operate.rect.width/2.0,y=(double)operate.rect.top+operate.rect.height/2.0;
        if(!isfinite(width) || !isfinite(height) || width<=1 || height<=1 ||
           operate.rect.width<=0 || operate.rect.height<=0 || x<0 || y<0 || x>=width || y>=height) return nil;
        region=[NSString stringWithFormat:@"point:%ld:%ld",(long)floor(x/width*16),(long)floor(y/height*24)];
    }
    else if([@[@"BACK",@"FORCE_BACK",@"SWIPE",@"SWIPE_UP",@"SWIPE_DOWN",@"SWIPE_LEFT",@"SWIPE_RIGHT"] containsObject:act])
        region=[@"gesture:" stringByAppendingString:[act isEqual:@"FORCE_BACK"] ? @"BACK" : act];
    // This is a local input-repetition heuristic, never a semantic identity,
    // locator, permission, navigation edge, recovered result or coverage count.
    return region ? [NSString stringWithFormat:@"%@|%@",screen.activity ?: @"",region] : nil;
}

- (void)noteVisualExecution:(PGOperate *)operate screen:(PGStepScreen *)screen receipt:(PGExecutionReceipt *)receipt
{
    if(!_visualContinuityActive || receipt.executionID.length==0 ||
       receipt.finalState!=XCUIApplicationStateRunningForeground ||
       [_visualReceipts containsObject:receipt.executionID] ||
       operate!=_visualReadyOperate) return;
    [_visualReceipts addObject:receipt.executionID];
    if(_visualReceipts.count>PGVisualHistoryLimit) [_visualReceipts removeObjectAtIndex:0];
    if(operate==_visualDiversion)
    {
        [_log recordEventType:@"visual_exploration" fields:@{@"phase":@"diversion_result",
            @"execution_id":receipt.executionID,
            @"attempted":receipt.injectionAttempted ? @YES : @NO,@"recovery":operate.act ?: @""}];
        _visualDiversion=nil;_visualRepeatedAttempts=0;_visualDiversionStage=(_visualDiversionStage+1)%3;
        NSDictionary *episode=_log.recovery.currentEpisode;
        if([episode[@"source"] isEqual:@"visual_uncertainty"])
            _visualVerificationEpisodeID=[episode[@"episode_id"] copy];
        return;
    }
    if(!receipt.injectionAttempted) return;
    NSString *region=[self visualRegionForOperate:operate screen:screen];
    if(region==nil) return;
    BOOL known=[_visualRegions containsObject:region];
    [_visualRegions removeObject:region];[_visualRegions addObject:region];
    if(_visualRegions.count>PGVisualHistoryLimit) [_visualRegions removeObjectAtIndex:0];
    _visualRepeatedAttempts=known ? _visualRepeatedAttempts+1 : 0;
    [_log recordEventType:@"visual_exploration" fields:@{@"phase":@"attempt",@"new_region":known ? @NO : @YES,
        @"execution_id":receipt.executionID,
        @"repeat_streak":@(_visualRepeatedAttempts),@"retained_regions":@(_visualRegions.count),
        @"retained_receipts":@(_visualReceipts.count),@"basis":@"unverified_input"}];
}

- (void)noteExecution:(PGOperate *)operate result:(PGOperateResult)result screen:(PGStepScreen *)screen
{
    [self noteExecution:operate result:result screen:screen receipt:nil];
}

- (void)noteExecution:(PGOperate *)operate result:(PGOperateResult)result screen:(PGStepScreen *)screen receipt:(PGExecutionReceipt *)receipt
{
    BOOL currentReceipt=receipt.executionID.length && operate==_executionReadyOperate &&
        ![_executionReceipts containsObject:receipt.executionID];
    if(currentReceipt)
    {
        if(_executionReceipts==nil) _executionReceipts=[NSMutableOrderedSet new];
        [_executionReceipts addObject:receipt.executionID];
        if(_executionReceipts.count>PGVisualHistoryLimit) [_executionReceipts removeObjectAtIndex:0];
        _executionReadyOperate=nil;
    }
    // Delivery is synchronous. Old/duplicate receipts, including an attempted
    // failure or lifecycle result, cannot clear a newer plan or its budget.
    // Source-less legacy callers keep their existing feedback contract.
    if(receipt!=nil && !currentReceipt && _ordinarySource.length) return;
    // Model cycle, decision meter and preference commands share this boundary;
    // only a current lifecycle result may release preparation/recovery state.
    if([@[@"RESTART",@"START",@"TERMINATE",@"HOME",@"SCHEMA"] containsObject:operate.act.uppercaseString ?: @""])
    {
        if([operate.restartSource isEqual:@"exploration_cycle"])
        {
            if(receipt != nil && receipt.injectionAttempted) [_outcomes softenAvoidedOnRestart];
            [_model notePlanningExecution:operate succeeded:result==PGOperateResultSuccess
                attempted:receipt!=nil && receipt.injectionAttempted executionID:receipt.executionID];
        }
        [self interrupt];return;
    }
    [self noteVisualExecution:operate screen:screen receipt:receipt];
    BOOL background = receipt.finalState == XCUIApplicationStateRunningBackground || receipt.finalState == XCUIApplicationStateRunningBackgroundSuspended;
    // Skipped may include a TYPE focus tap. Only a receipt proving no injection
    // attempt can leave the preceding execution's weak association intact.
    if(receipt != nil && !receipt.injectionAttempted && result == PGOperateResultSkipped && background)
    {
        [self retainExternalOrigin];
        return;
    }
    BOOL returned = result == PGOperateResultSuccess && (receipt == nil || receipt.injectionAttempted);
    NSString *bindingKey = [NSString stringWithFormat:@"%@|%@|%llu", operate.actionID ?: @"", screen.activity ?: @"", screen.fingerprint];
    NSUInteger previousBindingReobservations = [_bindingTransportReobservations[bindingKey] unsignedIntegerValue];
    BOOL bindingTransportReobserve = currentReceipt && !receipt.injectionAttempted &&
        result == PGOperateResultTargetNotFound && receipt.bindingRetryable && previousBindingReobservations == 0;
    if(bindingTransportReobserve)
    {
        if(_bindingTransportReobservations.count >= 1024)
        {
            [_bindingTransportReobservations removeObjectForKey:_bindingTransportReobservations.allKeys.firstObject];
        }
        _bindingTransportReobservations[bindingKey] = @1;
        [_log recordEventType:@"binding_reobserve" fields:@{
            @"action_id": operate.actionID ?: @"", @"activity": screen.activity ?: @"",
            @"fingerprint": @(screen.fingerprint), @"reason": @"snapshot_transport_retry",
            @"attempt": @1, @"injection_attempted": @NO}];
    }
    BOOL typePreparation = [operate.act.uppercaseString isEqual:@"TYPE"];
    if(!returned && currentReceipt && !receipt.injectionAttempted &&
       receipt.finalState == XCUIApplicationStateRunningForeground && ([PGTargetReadiness supportsOperate:operate] || typePreparation) &&
       !bindingTransportReobserve)
    {
        // The Runner did not inject this plan. Reuse the ordinary bounded
        // preparation memory so it can be retried only after fresh gate
        // observations and cooldown, without poisoning the unexplored graph.
        PGOperate *preparationOperate = operate;
        if(typePreparation)
        {
            // TYPE keeps its own keyboard readiness. Its selected query may
            // still be a legacy index; cooldowns require the unique source's
            // complete identity, never that index treated as a literal ID.
            PGElementNode *source = [PGElementQuery nodeForOperate:operate inNodes:screen.nodes];
            if(source != nil)
            {
                preparationOperate = [PGOperate new];
                preparationOperate.act = operate.act; preparationOperate.rect = operate.rect;
                preparationOperate.name = source.type;
                preparationOperate.queryIdentifier = source.identifier;
                preparationOperate.queryText = source.label;
            }
        }
        [_preparation beginOperate:preparationOperate nodes:screen.nodes];
        [_preparation cancelOperate:operate reason:@"execution_not_injected"];
    }
    [_model notePlanningExecution:operate succeeded:returned attempted:receipt == nil ? returned : receipt.injectionAttempted
        executionID:receipt.executionID foregroundOwned:receipt==nil || receipt.finalState==XCUIApplicationStateRunningForeground];
    BOOL back = [@[@"BACK",@"FORCE_BACK"] containsObject:operate.act.uppercaseString ?: @""];
    BOOL cycleSwipe = [operate.recoverySource isEqual:@"exploration_cycle"] &&
        [@[@"SWIPE_UP",@"SWIPE_DOWN"] containsObject:operate.act.uppercaseString ?: @""];
    NSDictionary *episode=_log.recovery.currentEpisode;
    if(returned && (back || cycleSwipe) && receipt.executionID.length && [_model.pendingPlanningExecutionID isEqual:receipt.executionID] &&
       [episode[@"origin_scene"] isEqual:@"ordinary"] && [episode[@"trigger"] isEqual:@"automatic_action"] &&
       [@[@"exploration_exhausted",@"exploration_cycle"] containsObject:episode[@"source"] ?: @""])
    {
        if(![_ordinaryPlanningExecutionID isEqual:receipt.executionID]) _ordinaryPlanningObservationID=nil;
        _ordinaryPlanningEpisodeID=[episode[@"episode_id"] copy];
        _ordinaryPlanningExecutionID=[receipt.executionID copy];
    }
    if(returned && back && _preparation.hasFailures &&
       (_preparation.exhaustionIssued || [operate.recoverySource isEqual:@"preparation_budget"]))
    {
        [_preparation noteRecoveryReturned];
        _retainingPreparationRecovery=YES;
        _preparationRecoveryEpisodeID=[_log.recovery.currentEpisode[@"episode_id"] copy];
    }
    else [_preparation noteExecutionSucceeded:returned];
    _recoveryOpportunity = !bindingTransportReobserve && operate.act.length > 0 && ![operate.act.uppercaseString isEqual:@"WAIT"];
    if(receipt != nil)
        [_outcomes noteExecution:operate succeeded:result == PGOperateResultSuccess sourceNodes:screen.nodes
                    executionID:receipt.executionID finishedAt:receipt.finishedAt];
    else [_outcomes noteExecution:operate succeeded:result == PGOperateResultSuccess sourceNodes:screen.nodes];
    _externalOriginTrusted = receipt != nil && receipt.injectionAttempted && result == PGOperateResultSuccess &&
        [@[@"CLICK", @"DOUBLE_TAP", @"LONG_PRESS", @"TYPE"] containsObject:operate.act.uppercaseString ?: @""];
    if(result != PGOperateResultSuccess)
    {
        if(receipt != nil && !receipt.injectionAttempted) [_model cancelUninjectedOperate:operate];
        else [_model discardLatestOperate];
    }
    if(background) [self retainExternalOrigin];
    else if(receipt != nil && receipt.finalState != XCUIApplicationStateRunningForeground) [self interrupt];
}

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
