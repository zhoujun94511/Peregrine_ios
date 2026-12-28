#import "PGModel+Execution.h"
#import "PGModelInternal.h"

@implementation PGModel (Execution)

- (BOOL)shouldReplanUnattributedOperate:(PGOperate *)operate
{
    return _observedPlanning && operate != nil && operate == self.latestOperate &&
        (_planningState != nil || _planningChoiceHadOrigin) &&
        (_planningChoicePage.length == 0 || _planningChoiceGraphState == nil);
}

- (void)notePlanningExecution:(PGOperate *)operate succeeded:(BOOL)succeeded attempted:(BOOL)attempted executionID:(NSString *)executionID
{
    [self notePlanningExecution:operate succeeded:succeeded attempted:attempted executionID:executionID foregroundOwned:YES];
}

- (void)notePlanningExecution:(PGOperate *)operate succeeded:(BOOL)succeeded attempted:(BOOL)attempted executionID:(NSString *)executionID foregroundOwned:(BOOL)foregroundOwned
{
    if(!_observedPlanning || _planningState==nil || operate!=self.latestOperate) return;
    if(operate==_planningCommittedOperate || (executionID.length && [executionID isEqual:_planningLastExecutionID])) return;
    _lastExternalExitCandidate = nil;
    _planningCommittedOperate=operate;_planningLastExecutionID=[executionID copy];
    NSString *action=operate.actionID ?: @"";
    BOOL cycle=operate==_explorationEscape;
    BOOL untried=[[_graph unexploredActionIDsForState:_planningChoiceGraphState] containsObject:action];
    if(attempted)
    {
        if(!_inputChoiceRestore) {_inputRestoreContinuationPage=nil;_inputRestoreContinuationValue=nil;}
        _inputWitnessCandidate=nil;
        for(NSMutableDictionary *w in _inputWitnesses)
            if([w[@"page"] isEqual:_planningChoicePage]) [w[@"dependents"] removeObject:action];
        // Pagination swipes reveal off-screen controls and must not burn the no-progress budget
        // (route legs intentionally retain no-progress accounting per form-scope contract).
        if(![action hasPrefix:@"pagination:"]) _stagnantAttempts++;
        if(_explorationRestartCooldown>0 && ![operate.restartSource isEqual:@"exploration_cycle"]) _explorationRestartCooldown--;
    }
    // A failed/denied escape also consumes its one bounded request; it cannot
    // be reissued forever. Ordinary zero-injection choices never advance this.
    if(cycle)
    {
        _explorationEscapeStage++;_explorationEscape=nil;
        if([operate.act isEqual:@"RESTART"] && attempted)
        {
            _consecutiveCycleRestarts++;
            // First restart keeps exact 8-attempt cooldown contract; repeated
            // non-novel restarts back off more aggressively (8 -> 20 -> 48 -> 96 -> 160)
            // so saturated apps spend budget on pagination/revisit instead of
            // churning ineffective BACK -> RESTART loops.
            NSUInteger cooldown = _consecutiveCycleRestarts <= 1 ? 8 :
                (_consecutiveCycleRestarts == 2 ? 20 :
                (_consecutiveCycleRestarts == 3 ? 48 :
                (_consecutiveCycleRestarts == 4 ? 96 : 160)));
            _explorationRestartCooldown=cooldown;_explorationEscapeStage=0;_cooldownRevisitCount=0;
            for(NSString *failedKey in [_routeFailures.allKeys copy])
            {
                NSUInteger count = _routeFailures[failedKey].unsignedIntegerValue;
                if(count <= 1)
                {
                    [_routeFailures removeObjectForKey:failedKey];
                    [_routeFailureOrder removeObject:failedKey];
                }
                else
                {
                    _routeFailures[failedKey] = @(count - 1);
                }
            }
            for(NSString *edgeKey in [_missedReplayEdges.allKeys copy])
            {
                NSUInteger state = _missedReplayEdges[edgeKey].unsignedIntegerValue;
                // Only clear transient single-miss entries on restart; retain
                // proven 2-miss stale edges (e.g. scroll/overlay states reset
                // by restart) until an actual navigation confirms them again.
                if(state <= 1)
                {
                    [_missedReplayEdges removeObjectForKey:edgeKey];
                    [_missedReplayOrder removeObject:edgeKey];
                }
            }
            _parentContinuationPage = nil;
            _parentContinuationExcludedAction = nil;
            [_planningPaginationScrolls removeAllObjects];
            [_routeDeferredActions removeAllObjects];
            [_navigationCycleGuard decayBlocksOnRestart];
            [self.selector clearBlockedActions];
            if(_consecutiveCycleRestarts >= 2)
            {
                [_routeDeferredGoals removeAllObjects];
                _routeGoalProbeCount = 0;
            }
            [self planningEvent:@{@"stage":@"cycle",@"phase":@"restart_cooldown",@"cooldown_attempts":@(cooldown),
                @"consecutive_restarts":@(_consecutiveCycleRestarts),
                @"stagnant_attempts":@(_stagnantAttempts),@"reason":@"restart_attempt_returned_or_failed"}];
        }
    }
    // Readiness may admit further observations after the choice. An actual
    // attempt belongs to that frozen plan origin, never the latest graph node.
    // This records an attempted plan, not delivery, navigation or coverage.
    BOOL recorded=attempted && action.length && _planningChoiceGraphState != nil;
    if(recorded)
    {
        [self.graph noteAttemptedActionID:action inState:_planningChoiceGraphState];
        if([_parentContinuationPage isEqual:_planningChoicePage])
        {
            _parentContinuationPage = nil;
            _parentContinuationExcludedAction = nil;
        }
        NSString *rangeBucket = _actionRangeKeyByAction[action];
        if(rangeBucket.length > 0)
        {
            if(_rangeSampleCounts == nil)
            {
                _rangeSampleCounts = [NSMutableDictionary dictionary];
                _rangeSampleOrder = [NSMutableOrderedSet orderedSet];
            }
            PGLRUDictSet(_rangeSampleCounts, _rangeSampleOrder, rangeBucket,
                @(_rangeSampleCounts[rangeBucket].unsignedIntegerValue + 1), PGModelMaxNavigationYieldEntries);
        }
    }
    if(![_planningChoicePage isEqual:_planningState.pageKey])
    {
        [_routeConfirmedLegs removeAllObjects];
        [_planningPointRegions removeAllObjects];self.selector.planningPointPressures=nil;
        if(attempted) [self.selector resetLearningWindow];
        [self planningEvent:@{@"stage":@"outcome",@"result":@"unknown",@"reason":@"stale_execution",
            @"action_id":action,@"execution_id":executionID ?: @"",@"attempted":@(attempted),@"attempt_recorded":@(recorded),
            @"from_page":_planningChoicePage ?: @"",@"observed_page":_planningState.pageKey ?: @""}];
        _planningPending=nil;_routeExpected=nil;return;
    }
    if(!foregroundOwned)
    {
        if(succeeded && attempted && action.length > 0 && _planningState != nil)
        {
            NSMutableDictionary *cand = [@{
                @"before": _planningState,
                @"action_id": action,
                @"execution_id": executionID ?: @"",
                @"route_expected": _routeExpected ?: @"",
                @"route_goal": _routeChoiceGoal ?: @"",
                @"selected_at": @(_planningChoiceStartedAt),
                @"observed_at": @(self.planningClock())
            } mutableCopy];
            if(_planningChoiceRoute != nil) cand[@"route_edge"] = _planningChoiceRoute;
            _lastExternalExitCandidate = cand;
        }
        [_routeConfirmedLegs removeAllObjects];
        [_planningPointRegions removeAllObjects];self.selector.planningPointPressures=nil;
        [self.selector resetLearningWindow];
        [self planningEvent:@{@"stage":@"outcome",@"result":@"unknown",@"reason":@"foreground_not_owned",
            @"action_id":action,@"execution_id":executionID ?: @"",@"attempted":@(attempted),@"attempt_recorded":@(recorded),
            @"from_page":_planningChoicePage ?: @""}];
        _planningPending=nil;_routeExpected=nil;return;
    }
    if(succeeded && attempted && untried && !cycle && !_inputChoiceRestore) [self noteExplorationNovelty:@"target"];
    if(_planningChoiceExhaustedBack && !attempted && executionID.length)
    {
        // An independent current zero-input receipt consumes a request budget,
        // never an actual-attempt/coverage budget or a verified failed exit.
        if(![_frontierBackRefusalPage isEqual:_planningChoicePage]) _frontierBackPreparationRefusals=0;
        _frontierBackRefusalPage=[_planningChoicePage copy];
        _frontierBackPreparationRefusals=MIN(2,_frontierBackPreparationRefusals+1);
        [self planningEvent:@{@"stage":@"cycle",@"phase":@"back_preparation_refused",@"execution_id":executionID,
            @"page_key":_planningChoicePage,@"request_count":@(_frontierBackPreparationRefusals),
            @"basis":@"current_zero_injection_receipt",@"attempted":@NO,@"attempt_recorded":@NO}];
    }
    if(_planningChoiceExhaustedBack && succeeded && attempted && executionID.length)
    {
        _frontierBackExecutionID=[executionID copy];_frontierBackOriginPage=[_planningChoicePage copy];
        _frontierBackObservedUnchanged=NO;
    }
    if(!succeeded || !attempted || action.length==0)
    {
        if([action hasPrefix:@"pagination:"] && _pendingPaginationPage.length > 0)
        {
            if(_pendingPaginationContentSig.length > 0)
            {
                [_planningPaginationScrolls[_pendingPaginationPage] removeObject:_pendingPaginationContentSig];
            }
            _pendingPaginationActionIDs = nil;
            _pendingPaginationPage = nil;
            _pendingPaginationContentSig = nil;
        }
        [_routeConfirmedLegs removeAllObjects];
        if(attempted) [self.selector resetLearningWindow];
        // Preparation denial says nothing about the learned route's delivery.
        // Actual attempted failures still consume its existing failure budget.
        if(attempted && _routeExpected.length)
        {
            if(_routeFailureOrder == nil) _routeFailureOrder = [NSMutableOrderedSet orderedSet];
            NSString *failKey = PGRouteFailureKey(_planningChoicePage, action);
            PGLRUDictSet(_routeFailures, _routeFailureOrder, failKey, @([_routeFailures[failKey] unsignedIntegerValue]+1), PGModelMaxRouteFailureEntries);
            NSString *predictedKey = PGPredictedEdgeKey(_planningChoicePage, action, _routeExpected);
            if(predictedKey.length > 0)
            {
                if(_missedReplayEdges == nil) { _missedReplayEdges = [NSMutableDictionary dictionary]; _missedReplayOrder = [NSMutableOrderedSet orderedSet]; }
                NSUInteger state = MIN((NSUInteger)2, _missedReplayEdges[predictedKey].unsignedIntegerValue + 1);
                PGLRUDictSet(_missedReplayEdges, _missedReplayOrder, predictedKey, @(state), PGModelMaxRouteFailureEntries);
            }
            [self noteTraversal:_planningChoiceRoute confirmed:NO startedAt:_planningChoiceStartedAt executionID:executionID];
            [self noteUnreachableRouteGoal:_routeChoiceGoal];
        }
        [self planningEvent:@{@"stage":@"execution",@"result":attempted ? @"failed" : @"not_injected",@"action_id":action,
            @"page_key":_planningState.pageKey,@"execution_id":executionID ?: @"",@"attempted":@(attempted),@"attempt_recorded":@(recorded)}];
        _planningPending=nil;_routeExpected=nil;return;
    }
    // Only a current, successful actual receipt advances this finite history.
    // Duplicate/zero/legacy receipts, stale origins and nonpoint operations
    // cannot age out a region. Keep repeated input events, not a deduped set.
    if(recorded && executionID.length &&
       [@[@"CLICK",@"DOUBLE_TAP",@"LONG_PRESS"] containsObject:operate.act])
    {
        NSDictionary *region=[_planningState pointRegionForActionID:action];
        NSArray *requestRect=@[@(operate.rect.left),@(operate.rect.top),@(operate.rect.width),@(operate.rect.height)];
        if(![region[@"rect"] isEqual:requestRect]) region=nil;
        if(_planningPointRegions==nil) _planningPointRegions=[NSMutableArray new];
        if(_planningPointRegions.count>=32) [_planningPointRegions removeObjectAtIndex:0];
        // Count every successful point event, even when its admitted source
        // cannot yield an unambiguous region. Empty slots cannot match a node.
        [_planningPointRegions addObject:region ?: @{}];
    }
    NSString *chosenCycleTag = _actionCycleTagByKey[action];
    NSMutableDictionary *pending=[@{@"before":_planningState,@"from":_planningGraphState,@"action_id":action,
        @"act":operate.act ?: @"",
        @"action_tag":chosenCycleTag.length > 0 ? chosenCycleTag : (operate.act ?: @""),
        @"route_action":[[PGRouteAction alloc] initWithOperate:operate],
        @"execution_id":executionID.length ? executionID : NSUUID.UUID.UUIDString,@"route_expected":_routeExpected ?: @"",
        @"cycle_escape":@(cycle),@"selected_at":@(_planningChoiceStartedAt)} mutableCopy];
    if(_inputChoiceRestore) pending[@"input_restore"]=_inputChoiceRestore;
    else if(self.selector.primaryFrontierActions && executionID.length && [operate.act isEqual:@"TYPE"] && _inputChoiceContext &&
            _planningState.valuesKnown && [_inputChoiceValue isEqual:_planningState.valueKey])
    {pending[@"input_target"]=_inputChoiceTarget;pending[@"input_context"]=_inputChoiceContext;}
    if(_planningChoiceRoute) pending[@"route_edge"]=_planningChoiceRoute;
    // Legacy nil-ID callbacks keep their old planning behavior, but their
    // synthesized pending ID is not evidence for a terminal arrival lease.
    if(_routeChoiceGoal.length && executionID.length) pending[@"route_goal"]=_routeChoiceGoal;
    BOOL sameIntent=_routeChoiceIntent && executionID.length && [_routeChoiceIntent[@"action"] isEqual:action] &&
        [_routeChoiceIntent[@"act"] isEqual:operate.act] &&
        [_routeChoiceIntent[@"text"] isEqual:[operate.act isEqual:@"TYPE"] ? (operate.text ?: @"") : @""] &&
        _planningState.valuesKnown && [_routeChoiceIntent[@"value"] isEqual:_planningState.valueKey];
    if(sameIntent) pending[@"route_intent"]=_routeChoiceIntent;
    else [_routeConfirmedLegs removeAllObjects];
    _routeObservationComparable=sameIntent;
    _planningPending=pending;
    _inputRestoreConfirmedObservations=0;
    _planningNoEffectWindow=_planningState.valuesKnown;
    _routeExpected=nil;_planningObservedKey=nil;_planningObservedCount=0;_planningTotalObservations=0;
    [self planningEvent:@{@"stage":@"execution",@"result":@"awaiting_observation",@"action_id":action,
        @"page_key":_planningState.pageKey,@"execution_id":_planningPending[@"execution_id"],@"attempted":@(attempted),@"attempt_recorded":@(recorded)}];
}

- (void)notePlanningBackVerification:(NSString *)result executionID:(NSString *)executionID
{
    if(!executionID.length || ![executionID isEqual:_frontierBackExecutionID]) return;
    if([result isEqual:@"not_recovered"] && _frontierBackObservedUnchanged &&
       [_frontierBackOriginPage isEqual:_planningState.pageKey])
    {
        _unproductiveFrontierBack=YES;
        [self planningEvent:@{@"stage":@"cycle",@"phase":@"ineffective_back",@"execution_id":executionID,
            @"page_key":_planningState.pageKey,@"basis":@"finished_original_page_verification",
            @"stagnant_attempts":@(_stagnantAttempts)}];
    }
    _frontierBackExecutionID=nil;_frontierBackOriginPage=nil;_frontierBackObservedUnchanged=NO;
}

- (void)interruptPlanningForExternalExit
{
    NSDictionary *source = _planningPending;
    if(source == nil && _lastExternalExitCandidate != nil)
    {
        NSTimeInterval age = self.planningClock() - [_lastExternalExitCandidate[@"observed_at"] doubleValue];
        if(isfinite(age) && age >= 0 && age <= 2.0)
        {
            source = _lastExternalExitCandidate;
        }
    }
    _lastExternalExitCandidate = nil;
    if(source != nil)
    {
        PGExplorationState *before = source[@"before"];
        NSString *pageKey = before.pageKey ?: @"";
        NSString *action = source[@"action_id"] ?: @"";
        NSString *expected = source[@"route_expected"] ?: @"";
        NSString *goal = source[@"route_goal"] ?: @"";
        NSString *execID = source[@"execution_id"] ?: @"";
        if(pageKey.length > 0 && action.length > 0 && ![action isEqual:@"BACK"])
        {
            BOOL wasRoute = expected.length > 0;
            if(wasRoute)
            {
                if(_routeFailureOrder == nil) _routeFailureOrder = [NSMutableOrderedSet orderedSet];
                NSString *failKey = PGRouteFailureKey(pageKey, action);
                NSUInteger nextFail = MAX((NSUInteger)2, [_routeFailures[failKey] unsignedIntegerValue] + 1);
                PGLRUDictSet(_routeFailures, _routeFailureOrder, failKey, @(nextFail), PGModelMaxRouteFailureEntries);
                NSString *predictedKey = PGPredictedEdgeKey(pageKey, action, expected);
                if(predictedKey.length > 0)
                {
                    if(_missedReplayEdges == nil) { _missedReplayEdges = [NSMutableDictionary dictionary]; _missedReplayOrder = [NSMutableOrderedSet orderedSet]; }
                    PGLRUDictSet(_missedReplayEdges, _missedReplayOrder, predictedKey, @2, PGModelMaxRouteFailureEntries);
                }
                [self noteTraversal:source[@"route_edge"] confirmed:NO startedAt:[source[@"selected_at"] doubleValue] executionID:execID];
                [self noteUnreachableRouteGoal:goal];
            }
            NSString *extKey = PGExternalExitKey(pageKey, action);
            if(_externalExitCounts == nil)
            {
                _externalExitCounts = [NSMutableDictionary dictionary];
                _externalExitCooldownUntil = [NSMutableDictionary dictionary];
                _externalExitOrder = [NSMutableOrderedSet orderedSet];
            }
            NSUInteger count = _externalExitCounts[extKey].unsignedIntegerValue + 1;
            [_externalExitOrder removeObject:extKey];
            [_externalExitOrder addObject:extKey];
            _externalExitCounts[extKey] = @(count);
            while(_externalExitOrder.count > PGModelMaxExternalExitEntries)
            {
                NSString *evicted = _externalExitOrder.firstObject;
                [_externalExitOrder removeObjectAtIndex:0];
                if(evicted != nil)
                {
                    [_externalExitCounts removeObjectForKey:evicted];
                    [_externalExitCooldownUntil removeObjectForKey:evicted];
                }
            }
            if(wasRoute || count >= 2)
            {
                NSInteger untilStep = self.decisionCount + (NSInteger)PGModelExternalExitCooldownSteps;
                _externalExitCooldownUntil[extKey] = @(untilStep);
                [self planningEvent:@{@"stage":@"external_exit_blocked",@"page_key":pageKey,@"action_id":action,
                    @"execution_id":execID,@"exit_count":@(count),@"was_route":@(wasRoute),
                    @"cooldown_until_step":@(untilStep)}];
            }
            else
            {
                [self planningEvent:@{@"stage":@"external_exit_observed",@"page_key":pageKey,@"action_id":action,
                    @"execution_id":execID,@"exit_count":@(count)}];
            }
        }
    }
    [self interruptPlanning];
}

- (void)interruptPlanning
{
    _lastExternalExitCandidate = nil;
    _contentAdvancePage = nil;
    _contentAdvanceAction = nil;
    _contentAdvanceContentKey = nil;
    _inputWitnessCandidate=nil;_inputChoiceContext=nil;_inputChoiceRestore=nil;
    _inputChoiceTarget=nil;_inputChoiceValue=nil;_inputRestoreConfirmedObservations=0;
    _inputRestoreContinuationPage=nil;_inputRestoreContinuationValue=nil;
    for(NSMutableDictionary *w in _inputWitnesses) w[@"away_count"]=@0;
    if(_planningPending) [self planningEvent:@{@"stage":@"outcome",@"result":@"unknown",@"reason":@"boundary",
        @"execution_id":_planningPending[@"execution_id"],@"action_id":_planningPending[@"action_id"]}];
    if(_pendingReplayWorkGoal.length > 0)
    {
        [self planningEvent:@{@"stage":@"replay_work",@"outcome":@"interrupted",@"goal":_pendingReplayWorkGoal}];
        _pendingReplayWorkGoal = nil;
    }
    _pendingPaginationActionIDs = nil;
    _pendingPaginationPage = nil;
    _pendingPaginationContentSig = nil;
    _lastForwardEntry = nil;
    _parentContinuationPage = nil;
    _parentContinuationExcludedAction = nil;
    _planningState=nil;_planningGraphState=nil;_planningPending=nil;_planningOutcome=nil;
    _planningObservedKey=nil;_planningObservedCount=0;_planningTotalObservations=0;_planningReward=0;_routeExpected=nil;
    _planningNoEffectWindow=NO;
    _routeChoiceGoal=nil;_routeArrivedGoal=nil;
    _routeChoiceIntent=nil;[_routeConfirmedLegs removeAllObjects];_routeObservationComparable=NO;
    _planningContrast=nil;_planningContrastPage=nil;
    [_planningPointRegions removeAllObjects];self.selector.planningPointPressures=nil;self.selector.planningSecondaryGesture=nil;
    // An interruption revokes pending input authority, but cannot prove a new
    // ordinary context or erase observed no-effect evidence.
    _routeDeparturePage=nil;_routeDepartureObservations=0;
    self.selector.nodeActionIdentity=nil;self.selector.nodePriorityIdentity=nil;self.selector.planningActionIDs=nil;self.selector.planningRouteAction=nil;self.selector.planningPreferredActionIDs=nil;
    _planningChoicePage=nil;
    _planningChoiceGraphState=nil;
    _planningChoiceRoute=nil;
    _explorationEscape=nil;_explorationExhausted=NO;_newPlanningPage=nil;
    _planningChoiceExhaustedBack=NO;_unproductiveFrontierBack=NO;
    _frontierBackPreparationRefusals=0;_frontierBackRefusalPage=nil;
    _frontierBackRecoveryNoRestart=NO;
    _frontierBackExecutionID=nil;_frontierBackOriginPage=nil;_frontierBackObservedUnchanged=NO;
    _explorationExhaustionReason=nil;
    if(_observedPlanning) [self.selector resetLearningWindow];
}


@end
