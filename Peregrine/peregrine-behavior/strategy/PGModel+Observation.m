#import "PGModel+Observation.h"
#import "PGModelInternal.h"

@implementation PGModel (Observation)

- (void)observeInputWitnesses:(PGExplorationState *)next
{
    if(_inputWitnessCandidate)
    {
        NSDictionary *candidate=_inputWitnessCandidate;_inputWitnessCandidate=nil;
        if(next.valuesKnown && [candidate[@"page"] isEqual:next.pageKey] && [candidate[@"to_value"] isEqual:next.valueKey])
        {
            if(_inputWitnesses==nil) _inputWitnesses=[NSMutableArray new];
            BOOL existing=NO;for(NSDictionary *w in _inputWitnesses) if([w[@"target"] isEqual:candidate[@"target"]]) existing=YES;
            if(!existing && _inputWitnesses.count<64)
            {
                NSMutableDictionary *w=[candidate mutableCopy];w[@"dependents"]=[NSMutableSet new];
                [_inputWitnesses addObject:w];
                [self planningEvent:@{@"stage":@"input_restore",@"phase":@"witness_confirmed",@"execution_id":w[@"execution_id"],
                    @"action_id":w[@"action"],@"witness_count":@(_inputWitnesses.count),@"observation_count":@2}];
            }
        }
    }
    for(NSMutableDictionary *w in _inputWitnesses)
    {
        // A protected/unknown interruption is not a confirmed ordinary
        // departure. Two comparable observations must corroborate it.
        if(!next.valuesKnown || [w[@"page"] isEqual:next.pageKey]) {w[@"away_count"]=@0;continue;}
        NSUInteger count=[w[@"away_page"] isEqual:next.pageKey] ? [w[@"away_count"] unsignedIntegerValue]+1 : 1;
        w[@"away_page"]=next.pageKey;w[@"away_count"]=@(MIN((NSUInteger)2,count));
        if(count>=2) w[@"departed"]=@YES;
    }
}
- (void)stageInputWitnessForResult:(NSString *)result next:(PGExplorationState *)next
{
    NSString *target=_planningPending[@"input_target"];PGExplorationState *before=_planningPending[@"before"];
    PGRouteAction *recipe=_planningPending[@"route_action"];
    NSDictionary *old=_planningPending[@"input_context"],*fresh=target ? [next valueContextForTargetKey:target] : nil;
    if(!self.selector.primaryFrontierActions || _planningPending[@"input_restore"] || !target || !fresh || !old ||
       ![result isEqual:@"value_changed"] || ![recipe.act isEqual:@"TYPE"] || recipe.text.length==0 || recipe.text.length>512 ||
       ![before.pageKey isEqual:next.pageKey] || ![old[@"others"] isEqual:fresh[@"others"]] || [old[@"target"] isEqual:fresh[@"target"]]) return;
    if(_inputWitnesses.count>=64) return;
    for(NSDictionary *w in _inputWitnesses) if([w[@"target"] isEqual:target]) return;
    _inputWitnessCandidate=@{@"target":target,@"page":next.pageKey,@"from_value":before.valueKey,@"to_value":next.valueKey,
        @"action":_planningPending[@"action_id"],@"recipe":recipe,@"execution_id":_planningPending[@"execution_id"]};
}
- (NSMutableDictionary *)inputRestorationForNodes:(NSArray<PGElementNode *> *)nodes available:(NSSet *)available frontier:(NSSet *)frontier
{
    if(!self.selector.primaryFrontierActions || !_planningState.valuesKnown) return nil;
    BOOL continuing=[_inputRestoreContinuationPage isEqual:_planningState.pageKey] &&
        [_inputRestoreContinuationValue isEqual:_planningState.valueKey];
    if(!continuing) {_inputRestoreContinuationPage=nil;_inputRestoreContinuationValue=nil;}
    NSArray *flat=[PGElementNode flattenedNodes:nodes];BOOL forward=NO;
    for(PGElementNode *node in flat)
    {
        NSString *key=[_planningState actionKeyForNode:node];if(!key || ![frontier containsObject:key]) continue;
        NSString *act=[self.selector primaryActForNode:node];
        if([act isEqual:@"TYPE"]) return nil; // Untried inputs first, without replay.
        if([act isEqual:@"CLICK"] && ![PGOverlayRules textIsBackAction:node.label]) forward=YES;
    }
    for(NSMutableDictionary *w in _inputWitnesses)
    {
        if(![w[@"departed"] boolValue] || [_inputRestoreRequests containsObject:w[@"target"]] ||
           ![w[@"page"] isEqual:_planningState.pageKey] || ![w[@"from_value"] isEqual:_planningState.valueKey] ||
           ![available containsObject:w[@"action"]]) continue;
        // Try new local work first. Remember that it existed at the returned
        // context: after those attempts, restoring the confirmed input may
        // expose a different enabled/value context for the same controls.
        if(forward) w[@"return_frontier"]=@YES;
        if((frontier.count && !continuing) || (![w[@"return_frontier"] boolValue] && [w[@"dependents"] count]==0)) continue;
        NSUInteger matches=0;
        for(PGElementNode *node in flat)
            if([[_planningState secondaryProbeKeyForNode:node] isEqual:w[@"target"]] &&
               [[_planningState actionKeyForNode:node] isEqual:w[@"action"]] && [[self.selector primaryActForNode:node] isEqual:@"TYPE"]) matches++;
        if(matches==1) return w;
    }
    _inputRestoreContinuationPage=nil;_inputRestoreContinuationValue=nil;return nil;
}
- (void)prepareInputRestoration:(NSDictionary *)witness
{
    if(_inputRestoreRequests==nil) _inputRestoreRequests=[NSMutableSet new];
    [_inputRestoreRequests addObject:witness[@"target"]];
    _inputChoiceRestore=@{@"target":witness[@"target"],@"page":witness[@"page"],@"to_value":witness[@"to_value"],@"action":witness[@"action"]};
    self.selector.planningActionIDs=[NSSet setWithObject:witness[@"action"]];
    self.selector.planningRouteAction=witness[@"recipe"];
    self.selector.planningPreferredActionIDs=nil;self.selector.planningPointPressures=nil;
    [self planningEvent:@{@"stage":@"input_restore",@"phase":@"requested",@"action_id":witness[@"action"],
        @"request_count":@(_inputRestoreRequests.count),@"attempt_recorded":@NO}];
}
- (NSDictionary *)routeIntentForRoute:(NSArray<PGTransition *> *)route available:(NSSet<NSString *> *)available nodes:(NSArray<PGElementNode *> *)nodes
{
    PGTransition *first=route.firstObject,*last=route.lastObject;
    if(first==nil || !first.routeAction.replayable || !_planningState.valuesKnown || available.count>512) return nil;
    NSArray *flat=[PGElementNode flattenedNodes:nodes];
    if(flat.count>512) return nil;
    for(PGElementNode *node in flat)
        if(node.visible && (node.enabled==nil || node.enabled.boolValue) && (node.clickable || node.interactive) &&
           [_planningState actionKeyForNode:node].length==0) return nil;
    // Complete semantic scheduling context only; never retain nodes, geometry,
    // locators or input authority. Content animation cannot recharge a cycle.
    return @{@"from":_planningState.pageKey,@"goal":last.to.key,@"action":first.actionID,@"expected":first.to.key,
        @"act":first.routeAction.act,@"text":first.routeAction.text ?: @"",@"value":_planningState.valueKey,
        @"available":[available copy]};
}
- (NSDictionary *)closedRouteForIntent:(NSDictionary *)intent
{
    if(intent==nil || _routeConfirmedLegs.count<2) return nil;
    if(![_routeConfirmedLegs.lastObject[@"intent"][@"expected"] isEqual:intent[@"from"]]) return nil;
    // Records are contiguous confirmed hops. At least two actual arrivals
    // must return to this origin; a normal A→B→C route never closes here.
    for(NSUInteger i=0;i+1<_routeConfirmedLegs.count;i++)
        if([_routeConfirmedLegs[i][@"intent"] isEqual:intent]) return _routeConfirmedLegs[i];
    return nil;
}
- (void)noteUnreachableRouteGoal:(NSString *)goalKey
{
    if(goalKey.length == 0) return;
    if(_unreachableGoalMisses == nil)
    {
        _unreachableGoalMisses = [NSMutableDictionary dictionary];
        _unreachableGoalCooldownUntil = [NSMutableDictionary dictionary];
        _unreachableGoalOrder = [NSMutableOrderedSet orderedSet];
    }
    NSUInteger misses = _unreachableGoalMisses[goalKey].unsignedIntegerValue + 1;
    [_unreachableGoalOrder removeObject:goalKey];
    [_unreachableGoalOrder addObject:goalKey];
    _unreachableGoalMisses[goalKey] = @(misses);
    NSUInteger cooldown = 0;
    if(misses >= 2)
    {
        cooldown = misses == 2 ? 32 : (misses == 3 ? 64 : (misses == 4 ? 128 : 256));
        _unreachableGoalCooldownUntil[goalKey] = @(self.decisionCount + (NSInteger)cooldown);
        [self planningEvent:@{@"stage":@"route_goal",@"phase":@"unreachable_cooldown",
            @"page_key":goalKey,@"misses":@(misses),@"cooldown_steps":@(cooldown)}];
    }
    while(_unreachableGoalOrder.count > PGModelMaxNavigationYieldEntries)
    {
        NSString *evicted = _unreachableGoalOrder.firstObject;
        [_unreachableGoalOrder removeObjectAtIndex:0];
        if(evicted != nil)
        {
            [_unreachableGoalMisses removeObjectForKey:evicted];
            [_unreachableGoalCooldownUntil removeObjectForKey:evicted];
        }
    }
}
- (void)noteTraversal:(PGTransition *)edge confirmed:(BOOL)confirmed startedAt:(NSTimeInterval)started executionID:(NSString *)executionID
{
    if(edge==nil) return;
    double elapsed=(self.planningClock()-started)*1000;
    BOOL measured=isfinite(elapsed) && elapsed>0 && isfinite(started) && started>=0;
    [self.graph noteTraversalForTransition:edge confirmed:confirmed elapsedMilliseconds:measured?elapsed:0];
    [self planningEvent:@{@"stage":@"route_feedback",@"execution_id":executionID ?: @"",@"action_id":edge.actionID,
        @"from_page":edge.from.key,@"route_expected":edge.to.key,@"route_action_type":edge.routeAction.act ?: @"",
        @"confirmed_arrival":@(confirmed),@"timing_measured":@(measured),@"selection_to_confirmation_ms":@(measured?elapsed:0),
        @"estimated_cost_ms":@(edge.routeCostMilliseconds),@"cost_samples":@(edge.routeCostSamples),
        @"confirmed_arrivals":@(edge.confirmedArrivals),@"failed_arrivals":@(edge.failedArrivals)}];
}
- (void)observePlanningNodes:(NSArray<PGElementNode *> *)nodes activity:(NSString *)activity
{
    _observedPlanning=YES;
    if(_planningMemory==nil) {_planningMemory=[PGExplorationStateMemory new];_routeFailures=[NSMutableDictionary new];_routeFailureOrder=[NSMutableOrderedSet new];}
    PGExplorationState *next=[_planningMemory observeNodes:nodes activity:activity];
    _planningOutcome=nil;
    if(next==nil) {[self interruptPlanning];return;}
    if(next.pageKey.length > 0 && _unreachableGoalMisses[next.pageKey] != nil)
    {
        [_unreachableGoalMisses removeObjectForKey:next.pageKey];
        [_unreachableGoalCooldownUntil removeObjectForKey:next.pageKey];
        [_unreachableGoalOrder removeObject:next.pageKey];
    }
    if(self.selector.primaryFrontierActions) [self observeInputWitnesses:next];
    if(!next.valuesKnown || (!_planningPending && _routeConfirmedLegs.count &&
        ![_routeConfirmedLegs.lastObject[@"intent"][@"expected"] isEqual:next.pageKey]))
        [_routeConfirmedLegs removeAllObjects];
    if(!_planningPending)
    {
        _lastLoopKey = [PGNavigationCycleGuard navigationLoopKeyForNodes:nodes activity:activity];
    }
    if(_routeArrivedGoal && ![_routeArrivedGoal[@"page_key"] isEqual:next.pageKey]) _routeArrivedGoal=nil;
    if(!_planningPending && _pendingReplayWorkGoal.length > 0 && ![_pendingReplayWorkGoal isEqual:next.pageKey])
    {
        _pendingReplayWorkGoal = nil;
    }
    if(_routeDeferredActions.count)
    {
        if([next.pageKey isEqual:_routeDeferredPage])
        {_routeDeparturePage=nil;_routeDepartureObservations=0;}
        else
        {
            _routeDepartureObservations=[_routeDeparturePage isEqual:next.pageKey] ? _routeDepartureObservations+1 : 1;
            _routeDeparturePage=[next.pageKey copy];
            if(_routeDepartureObservations>=2)
            {
                [self planningEvent:@{@"stage":@"route_deferred",@"phase":@"released",@"reason":@"stable_other_ordinary_page",
                    @"from_page":_routeDeferredPage,@"observed_page":next.pageKey,@"action_count":@(_routeDeferredActions.count)}];
                [_routeDeferredActions removeAllObjects];_routeDeferredPage=nil;
                _routeDeparturePage=nil;_routeDepartureObservations=0;
            }
        }
    }
    if(![_planningContrastPage isEqual:next.pageKey]) {_planningContrast=nil;_planningContrastPage=nil;}
    if(_planningState && ![_planningState.activity isEqual:next.activity]) [_planningPointRegions removeAllObjects];
    _planningState=next;BOOL created=NO;
    _planningGraphState=[self.graph stateForKey:next.pageKey activity:next.activity created:&created];
    if(created) _newPlanningPage=[next.pageKey copy];
    __weak PGModel *weakSelf=self;
    self.selector.nodeActionIdentity=^NSString *(PGElementNode *node) {return [weakSelf.planningState actionKeyForNode:node];};
    self.selector.nodePriorityIdentity=^NSString *(PGElementNode *node) {return [weakSelf.planningState secondaryProbeKeyForNode:node];};
    self.selector.planningActionIDs=nil;self.selector.planningRouteAction=nil;self.selector.planningPreferredActionIDs=nil;self.selector.planningPointPressures=nil;self.selector.planningSecondaryGesture=nil;
    if(_planningPending != nil)
    {
        PGExplorationState *before=_planningPending[@"before"];
        NSString *expected=_planningPending[@"route_expected"];
        _routeObservationComparable=_routeObservationComparable && next.valuesKnown;
        if(!_routeObservationComparable) [_routeConfirmedLegs removeAllObjects];
        BOOL different=![before.pageKey isEqual:next.pageKey];
        _planningNoEffectWindow=_planningNoEffectWindow && !different && before.valuesKnown && next.valuesKnown &&
            [before.valueKey isEqual:next.valueKey];
        _planningTotalObservations++;
        _planningObservedCount=[_planningObservedKey isEqual:next.pageKey] ? _planningObservedCount+1 : 1;
        _planningObservedKey=next.pageKey;
        if(_planningPending[@"input_restore"])
        {
            NSDictionary *restore=_planningPending[@"input_restore"];
            BOOL matches=next.valuesKnown && [restore[@"page"] isEqual:next.pageKey] && [restore[@"to_value"] isEqual:next.valueKey];
            _inputRestoreConfirmedObservations=matches ? _inputRestoreConfirmedObservations+1 : 0;
            if(_inputRestoreConfirmedObservations<2 && _planningTotalObservations<3)
            {
                _planningOutcome=@{@"result":@"awaiting_observation",@"execution_id":_planningPending[@"execution_id"]};
                return;
            }
            BOOL confirmed=_inputRestoreConfirmedObservations>=2;
            _inputRestoreContinuationPage=confirmed ? next.pageKey : nil;
            _inputRestoreContinuationValue=confirmed ? next.valueKey : nil;
            _planningOutcome=@{@"stage":@"outcome",@"result":confirmed ? @"value_changed" : @"unknown",
                @"input_restore_result":confirmed ? @"confirmed" : @"unconfirmed",
                @"action_id":_planningPending[@"action_id"],@"execution_id":_planningPending[@"execution_id"],
                @"from_page":before.pageKey,@"to_page":next.pageKey,@"route_failed":@NO};
            [self planningEvent:@{@"stage":@"input_restore",@"phase":confirmed ? @"confirmed" : @"unconfirmed",
                @"execution_id":_planningPending[@"execution_id"],@"observation_count":@(_planningTotalObservations),@"navigation_credited":@NO}];
            [self planningEvent:_planningOutcome];
            // Replaying a local effect is never new navigation/reward, even
            // when the input unexpectedly opens another page.
            _planningReward=0;_newPlanningPage=nil;[_routeConfirmedLegs removeAllObjects];
            if(!confirmed) {[self.selector resetLearningWindow];_planningContrast=nil;_planningContrastPage=nil;}
            _planningPending=nil;_inputRestoreConfirmedObservations=0;
            _planningObservedKey=nil;_planningObservedCount=0;_planningTotalObservations=0;
            return;
        }
        // An old or intermediate frame does not immediately falsify an earned
        // route. Reuse the same finite observation window, without another
        // input; a newly arrived target still requires two stable observations.
        BOOL routeMismatch=expected.length && ![expected isEqual:next.pageKey];
        if((routeMismatch || (different && _planningObservedCount<2)) && _planningTotalObservations<3)
        {
            _planningOutcome=@{@"result":@"awaiting_observation",@"execution_id":_planningPending[@"execution_id"],
                @"observation_count":@(_planningTotalObservations),@"route_expected":expected ?: @""};
            if(expected.length) [self planningEvent:@{@"stage":@"route_observation",@"result":@"awaiting_observation",
                @"execution_id":_planningPending[@"execution_id"],@"action_id":_planningPending[@"action_id"],
                @"observed_page":next.pageKey,@"route_expected":expected,@"observation_count":@(_planningTotalObservations),
                @"observation_limit":@3}];
            return;
        }
        NSString *result=different && _planningObservedCount<2 ? @"unknown" : (different ? @"navigation" :
            (!before.valuesKnown || !next.valuesKnown ? @"unknown" :
             (![before.valueKey isEqual:next.valueKey] ? @"value_changed" :
              (![before.contentKey isEqual:next.contentKey] ? @"content_changed" : @"unchanged"))));
        NSString *action=_planningPending[@"action_id"];
        NSString *nextLoopKey = [PGNavigationCycleGuard navigationLoopKeyForNodes:nodes activity:activity];
        NSString *fromLoopKey = _lastLoopKey.length > 0 ? _lastLoopKey : nextLoopKey;
        if(next.pageKey.length > 0 && nextLoopKey.length > 0)
        {
            if(_loopKeyByPageKey == nil)
            {
                _loopKeyByPageKey = [NSMutableDictionary dictionary];
                _loopKeyOrder = [NSMutableOrderedSet orderedSet];
            }
            PGLRUDictSet(_loopKeyByPageKey, _loopKeyOrder, next.pageKey, nextLoopKey, PGModelMaxLoopKeyEntries);
        }
        if(([result isEqual:@"navigation"] || different) &&
           fromLoopKey.length > 0 && nextLoopKey.length > 0 &&
           ![fromLoopKey isEqual:nextLoopKey])
        {
            NSString *tagForEdge = [_planningPending[@"action_tag"] length] > 0 ? _planningPending[@"action_tag"] : _planningPending[@"act"];
            NSString *semEdge = [PGNavigationCycleGuard semanticEdgeKeyFromLoop:fromLoopKey toLoop:nextLoopKey actionTag:tagForEdge];
            NSString *compositeKey = PGSemanticEdgeCompositeKey(fromLoopKey, action);
            if(compositeKey.length > 0 && semEdge.length > 0)
            {
                if(_semanticEdgeByActionID == nil)
                {
                    _semanticEdgeByActionID = [NSMutableDictionary dictionary];
                    _semanticEdgeOrder = [NSMutableOrderedSet orderedSet];
                }
                PGLRUDictSet(_semanticEdgeByActionID, _semanticEdgeOrder, compositeKey, semEdge, PGModelMaxSemanticEdgeEntries);
            }
            PGNavigationCycleVerdict *cycleVerdict = [_navigationCycleGuard recordTransitionFromLoop:fromLoopKey toLoop:nextLoopKey physicalEdge:action semanticEdge:semEdge];
            if(cycleVerdict.detected)
            {
                // Rely on PGNavigationCycleGuard's TTL-bounded cycleBlocked filter
                // rather than permanent selector blacklisting so tab/hub bridges
                // can recover during long runs.
                [self planningEvent:@{
                    @"stage": @"navigation_cycle_detected",
                    @"reason": cycleVerdict.reason ?: @"",
                    @"period": @(cycleVerdict.period),
                    @"repetitions": @(cycleVerdict.repetitions),
                    @"blocked_physical_edges": @(cycleVerdict.blockedPhysicalEdges.count),
                    @"blocked_semantic_edges": @(cycleVerdict.blockedSemanticEdges.count)
                }];
            }
        }
        else
        {
            [_navigationCycleGuard tickStep];
        }
        _lastLoopKey = nextLoopKey;
        BOOL routeFailed=expected.length && (![expected isEqual:next.pageKey] || ![result isEqual:@"navigation"]);
        if(routeFailed)
        {
            if(_routeFailureOrder == nil) _routeFailureOrder = [NSMutableOrderedSet orderedSet];
            NSString *failKey = PGRouteFailureKey(before.pageKey, action);
            PGLRUDictSet(_routeFailures, _routeFailureOrder, failKey, @([_routeFailures[failKey] unsignedIntegerValue]+1), PGModelMaxRouteFailureEntries);
            NSString *predictedKey = PGPredictedEdgeKey(before.pageKey, action, expected);
            if(predictedKey.length > 0)
            {
                if(_missedReplayEdges == nil) { _missedReplayEdges = [NSMutableDictionary dictionary]; _missedReplayOrder = [NSMutableOrderedSet orderedSet]; }
                NSUInteger state = MIN((NSUInteger)2, _missedReplayEdges[predictedKey].unsignedIntegerValue + 1);
                PGLRUDictSet(_missedReplayEdges, _missedReplayOrder, predictedKey, @(state), PGModelMaxRouteFailureEntries);
            }
            [self noteTraversal:_planningPending[@"route_edge"] confirmed:NO startedAt:[_planningPending[@"selected_at"] doubleValue]
                executionID:_planningPending[@"execution_id"]];
            [self noteUnreachableRouteGoal:_planningPending[@"route_goal"]];
            // This is observed lack of effect, not a claim about the touch
            // receiver or permanent reachability. Do not classify wrong-page,
            // unknown-value, boundary or zero-input outcomes as no effect.
            if([action hasPrefix:@"e1:"] && _planningNoEffectWindow && _planningObservedCount>=2 &&
               [@[@"unchanged",@"content_changed"] containsObject:result])
            {
                if(_routeDeferredActions==nil) _routeDeferredActions=[NSMutableOrderedSet new];
                if(![_routeDeferredPage isEqual:before.pageKey]) [_routeDeferredActions removeAllObjects];
                _routeDeferredPage=[before.pageKey copy];
                if(_routeDeferredActions.count>=128 && ![_routeDeferredActions containsObject:action]) [_routeDeferredActions removeObjectAtIndex:0];
                [_routeDeferredActions addObject:action];_routeDeparturePage=nil;_routeDepartureObservations=0;
                [self planningEvent:@{@"stage":@"route_deferred",@"phase":@"retained",@"reason":@"unchanged_origin_after_route",
                    @"execution_id":_planningPending[@"execution_id"],@"action_id":action,@"from_page":before.pageKey,
                    @"observation_count":@(_planningTotalObservations),@"actual_failures":_routeFailures[action]}];
            }
        }
        // Content/value/no-change observations remain outcomes, not navigation
        // edges. An early unchanged capture may precede an external launch.
        BOOL newEdge=[result isEqual:@"navigation"] && !routeFailed &&
            [self.graph transitionFrom:_planningPending[@"from"] actionID:action to:_planningGraphState]==nil;
        BOOL cycle=[_planningPending[@"cycle_escape"] boolValue];
        if([result isEqual:@"navigation"] && !routeFailed)
        {
            // Any confirmed navigation heals prior transient misses on that edge.
            NSString *confirmedEdgeKey = PGPredictedEdgeKey(before.pageKey, action, next.pageKey);
            if(confirmedEdgeKey.length > 0 && _missedReplayEdges[confirmedEdgeKey] != nil)
            {
                [_missedReplayEdges removeObjectForKey:confirmedEdgeKey];
                [_missedReplayOrder removeObject:confirmedEdgeKey];
            }
            NSString *confirmedFailKey = PGRouteFailureKey(before.pageKey, action);
            if(confirmedFailKey.length > 0 && _routeFailures[confirmedFailKey] != nil)
            {
                [_routeFailures removeObjectForKey:confirmedFailKey];
                [_routeFailureOrder removeObject:confirmedFailKey];
            }
            _planningContrast=before.schedulingContrast;_planningContrastPage=[next.pageKey copy];
            PGTransition *edge=[self.graph addTransitionFrom:_planningPending[@"from"] actionID:action to:_planningGraphState];
            edge.routeAction=_planningPending[@"route_action"];
            [self noteTraversal:edge confirmed:YES startedAt:[_planningPending[@"selected_at"] doubleValue]
                executionID:_planningPending[@"execution_id"]];
            if(next.pageKey.length > 0)
            {
                PGLRUSetAdd(self.seenActivities, next.pageKey, PGModelMaxSeenActivities);
                self.selector.seenActivities = [self.seenActivities.set copy];
                if(action.length > 0) [self.reuse noteAction:action reachedActivity:next.pageKey];
                [self saveReuseIfDue];
            }
        }
        // An unexpected stable page does not confirm the learned route. Keep
        // its actual attempt/failure, without rewarding unknown progress or
        // renewing the finite no-progress/recovery budgets.
        BOOL newPage=[result isEqual:@"navigation"] && !routeFailed && [_newPlanningPage isEqual:next.pageKey];
        if(newPage || (newEdge && !cycle)) [self noteExplorationNovelty:newPage ? @"page" : @"edge"];
        // Scroll evidence (NewlyVisibleCandidates) for pagination swipes using
        // structural discovery IDs so temporary avoidance resets do not fake progress.
        if(_pendingPaginationPage.length > 0 && [_pendingPaginationPage isEqual:before.pageKey] &&
           [action hasPrefix:@"pagination:"])
        {
            NSSet<NSString *> *afterDiscovered = [self.selector discoveredActionIDsForNodes:nodes activity:activity];
            NSMutableSet<NSString *> *newlyVisible = [afterDiscovered mutableCopy];
            if(_pendingPaginationActionIDs.count > 0) [newlyVisible minusSet:_pendingPaginationActionIDs];
            BOOL contentMoved = before.contentKey.length > 0 && next.contentKey.length > 0 && ![before.contentKey isEqual:next.contentKey];
            BOOL scrollProgressed = newlyVisible.count > 0 || contentMoved;
            [self planningEvent:@{@"stage":@"scroll_evidence",@"page_key":before.pageKey,@"action_id":action,
                @"newly_visible_candidates":@(newlyVisible.count),@"content_moved":@(contentMoved),@"progressed":@(scrollProgressed)}];
            if(!scrollProgressed && !different)
            {
                NSMutableSet<NSString *> *scrolled = _planningPaginationScrolls[before.pageKey];
                if(scrolled != nil)
                {
                    while(scrolled.count < 6) [scrolled addObject:[NSString stringWithFormat:@"exhausted:%lu", (unsigned long)scrolled.count]];
                }
            }
            _pendingPaginationActionIDs = nil;
            _pendingPaginationPage = nil;
            _pendingPaginationContentSig = nil;
        }
        // Track immediate ping-pong return, dismissed-panel entry cooldown,
        // same-family child return cooldown, named list-row stability, and parent continuation.
        BOOL immediateReturn = NO;
        BOOL isBackAct = [_planningPending[@"act"] isEqual:@"BACK"] || [action isEqual:@"BACK"];
        if([result isEqual:@"navigation"] && !routeFailed)
        {
            if(!isBackAct && !newPage && !newEdge && _lastDeparturePage.length > 0 &&
               [_lastDeparturePage isEqual:next.pageKey] && (self.decisionCount - _lastDepartureStep) <= 2)
            {
                immediateReturn = YES;
            }
            // Check if this navigation immediately returned from _lastForwardEntry to its origin.
            if(_lastForwardEntry != nil && [_lastForwardEntry[@"to"] isEqual:before.pageKey] &&
               [_lastForwardEntry[@"from"] isEqual:next.pageKey] &&
               (self.decisionCount - [_lastForwardEntry[@"step"] integerValue]) <= 2 &&
               !newPage && !newEdge)
            {
                NSString *entryAction = _lastForwardEntry[@"action"];
                NSString *entryFrom = _lastForwardEntry[@"from"];
                NSString *entryTo = _lastForwardEntry[@"to"];
                NSString *entryKey = [NSString stringWithFormat:@"%@|%@", entryFrom, entryAction];
                if(isBackAct || immediateReturn || [_planningPending[@"cycle_escape"] boolValue])
                {
                    if(_dismissedEntryCounts == nil)
                    {
                        _dismissedEntryCounts = [NSMutableDictionary dictionary];
                        _dismissedEntryCooldownUntil = [NSMutableDictionary dictionary];
                        _dismissedEntryOrder = [NSMutableOrderedSet orderedSet];
                        _dismissedCooldownOrder = [NSMutableOrderedSet orderedSet];
                    }
                    if(_dismissedEntryCooldownUntil[entryKey].integerValue <= self.decisionCount)
                    {
                        NSUInteger dCount = _dismissedEntryCounts[entryKey].unsignedIntegerValue + 1;
                        if(dCount >= 3)
                        {
                            PGLRUDictSet(_dismissedEntryCounts, _dismissedEntryOrder, entryKey, @0, PGModelMaxNavigationYieldEntries);
                            NSNumber *until = @(self.decisionCount + (NSInteger)PGModelDismissedEntryCooldownSteps);
                            PGLRUDictSet(_dismissedEntryCooldownUntil, _dismissedCooldownOrder, entryKey, until, PGModelMaxNavigationYieldEntries);
                            [self planningEvent:@{@"stage":@"dismissed_entry_cooldown",@"page_key":entryFrom,
                                @"action_id":entryAction,@"dismiss_count":@(dCount),
                                @"cooldown_until_step":until}];
                        }
                        else
                        {
                            PGLRUDictSet(_dismissedEntryCounts, _dismissedEntryOrder, entryKey, @(dCount), PGModelMaxNavigationYieldEntries);
                        }
                    }
                    NSString *entryFamily = _lastForwardEntry[@"family"];
                    if(entryFamily.length > 0)
                    {
                        NSString *famKey = [NSString stringWithFormat:@"%@|%@|%@", entryFrom, entryFamily, entryTo];
                        if(_familyReturnTracker == nil)
                        {
                            _familyReturnTracker = [NSMutableDictionary dictionary];
                            _familyReturnOrder = [NSMutableOrderedSet orderedSet];
                        }
                        NSMutableDictionary *rec = _familyReturnTracker[famKey];
                        if(rec == nil)
                        {
                            rec = [@{@"controls": [NSMutableSet set], @"count": @0, @"cooldown_until": @0} mutableCopy];
                            PGLRUDictSet(_familyReturnTracker, _familyReturnOrder, famKey, rec, PGModelMaxNavigationYieldEntries);
                        }
                        if([rec[@"cooldown_until"] integerValue] <= self.decisionCount)
                        {
                            [(NSMutableSet *)rec[@"controls"] addObject:entryAction];
                            NSUInteger fCount = [rec[@"count"] unsignedIntegerValue] + 1;
                            if(fCount >= 3 && [(NSMutableSet *)rec[@"controls"] count] >= 2)
                            {
                                NSUInteger distinctCount = [(NSMutableSet *)rec[@"controls"] count];
                                rec[@"cooldown_until"] = @(self.decisionCount + (NSInteger)PGModelChildReturnCooldownSteps);
                                rec[@"count"] = @0;
                                [(NSMutableSet *)rec[@"controls"] removeAllObjects];
                                [self planningEvent:@{@"stage":@"family_return_cooldown",@"page_key":entryFrom,
                                    @"family_shape":entryFamily,@"destination":entryTo,@"return_count":@(fCount),
                                    @"distinct_controls":@(distinctCount),
                                    @"cooldown_until_step":rec[@"cooldown_until"]}];
                            }
                            else
                            {
                                rec[@"count"] = @(fCount);
                            }
                        }
                    }
                }
                _lastForwardEntry = nil;
            }
            else if(!isBackAct && !cycle)
            {
                NSString *famShape = _actionFamilyByKey[action] ?: @"";
                NSString *rowID = _actionRowByKey[action] ?: @"";
                _lastForwardEntry = @{@"from": before.pageKey ?: @"", @"action": action ?: @"",
                    @"to": next.pageKey ?: @"", @"step": @(self.decisionCount),
                    @"family": famShape, @"row": rowID};
                // Named list-row destination stability tracking for freshListPeer substitution.
                if(rowID.length > 0 && before.pageKey.length > 0 && next.pageKey.length > 0)
                {
                    if(_listRowDestinations == nil)
                    {
                        _listRowDestinations = [NSMutableDictionary dictionary];
                        _listRowOrder = [NSMutableOrderedSet orderedSet];
                    }
                    NSString *rowKey = [NSString stringWithFormat:@"%@|%@", before.pageKey, rowID];
                    NSMutableDictionary *rowRec = _listRowDestinations[rowKey];
                    if(rowRec == nil)
                    {
                        rowRec = [@{@"destination": next.pageKey, @"count": @1, @"mixed": @NO} mutableCopy];
                        PGLRUDictSet(_listRowDestinations, _listRowOrder, rowKey, rowRec, PGModelMaxNavigationYieldEntries);
                    }
                    else
                    {
                        if(![rowRec[@"destination"] isEqual:next.pageKey]) rowRec[@"mixed"] = @YES;
                        rowRec[@"count"] = @([rowRec[@"count"] unsignedIntegerValue] + 1);
                    }
                }
                // Parent continuation: remember parent if it still has unexplored local work.
                PGState *fromGraphState = _planningPending[@"from"];
                if(fromGraphState != nil && [self.graph unexploredActionIDsForState:fromGraphState].count > 0)
                {
                    _parentContinuationPage = [before.pageKey copy];
                    _parentContinuationExcludedAction = [action copy];
                    _parentContinuationStep = self.decisionCount;
                }
            }
            else
            {
                _lastForwardEntry = nil;
            }
            _lastDeparturePage = [before.pageKey copy];
            _lastDepartureStep = self.decisionCount;
        }
        NSString *goal=_planningPending[@"route_goal"];
        if(!routeFailed && [result isEqual:@"navigation"] && goal.length && [goal isEqual:expected])
        {
            _routeArrivedGoal=@{@"page_key":goal,@"execution_id":_planningPending[@"execution_id"]};
            _pendingReplayWorkGoal=[goal copy];
        }
        NSDictionary *intent=_planningPending[@"route_intent"];
        if(intent && _routeObservationComparable && !routeFailed && [result isEqual:@"navigation"])
        {
            if(_routeConfirmedLegs==nil) _routeConfirmedLegs=[NSMutableArray new];
            if(_routeConfirmedLegs.count && ![_routeConfirmedLegs.lastObject[@"intent"][@"expected"] isEqual:intent[@"from"]])
                [_routeConfirmedLegs removeAllObjects];
            if(_routeConfirmedLegs.count>=16) [_routeConfirmedLegs removeObjectAtIndex:0];
            [_routeConfirmedLegs addObject:@{@"intent":intent,@"execution_id":_planningPending[@"execution_id"]}];
        }
        else [_routeConfirmedLegs removeAllObjects];
        if([_planningPending[@"execution_id"] isEqual:_frontierBackExecutionID] && !routeFailed &&
           [@[@"unchanged",@"content_changed"] containsObject:result])
        {
            // Tentative only: a delayed navigation may still finish this Back.
            _frontierBackObservedUnchanged=YES;
        }
        _newPlanningPage=nil;
        if(routeFailed) result=@"unknown";
        [self stageInputWitnessForResult:result next:next];
        // Unknown is a gap, not an observed zero reward. Keep learned weights
        // and real attempts, but never join later rewards across this boundary.
        if([result isEqual:@"unknown"])
        {
            [_planningPointRegions removeAllObjects];
            [self.selector resetLearningWindow];_planningContrast=nil;_planningContrastPage=nil;
        }
        _planningReward=[result isEqual:@"navigation"] ? (newPage ? 1.0 : ((newEdge && !cycle) ? 0.6 : (immediateReturn ? -0.5 : 0.0))) :
            ([result isEqual:@"value_changed"] ? 0.25 : ([result isEqual:@"content_changed"] ? 0.1 : ([result isEqual:@"unknown"] ? 0.0 : -0.25)));
        _planningOutcome=@{@"stage":@"outcome",@"result":result,@"from_page":before.pageKey,@"to_page":next.pageKey,
            @"action_id":action,@"execution_id":_planningPending[@"execution_id"],@"route_failed":@(routeFailed),
            @"route_expected":expected ?: @"",@"observation_count":@(_planningTotalObservations),
            @"new_page":@(newPage),@"new_edge":@(newEdge),@"immediate_return":@(immediateReturn),
            @"stagnant_attempts":@(_stagnantAttempts)};
        [self planningEvent:_planningOutcome];
        if([result isEqual:@"content_changed"] && !routeFailed && !cycle &&
           [_planningPending[@"act"] isEqual:@"CLICK"] && ![action isEqual:@"BACK"] &&
           before.pageKey.length > 0 && action.length > 0 &&
           next.contentKey.length > 0 && ![before.contentKey isEqual:next.contentKey])
        {
            if(_contentAdvanceSeenKeys == nil) _contentAdvanceSeenKeys = [NSMutableOrderedSet orderedSet];
            NSString *beforeKey = [NSString stringWithFormat:@"%@|%@", before.pageKey, before.contentKey ?: @""];
            NSString *nextKey = [NSString stringWithFormat:@"%@|%@", next.pageKey, next.contentKey];
            PGLRUSetAdd(_contentAdvanceSeenKeys, beforeKey, 512);
            if(![_contentAdvanceSeenKeys containsObject:nextKey])
            {
                PGLRUSetAdd(_contentAdvanceSeenKeys, nextKey, 512);
                _contentAdvancePage = [next.pageKey copy];
                _contentAdvanceAction = [action copy];
                _contentAdvanceContentKey = [next.contentKey copy];
            }
            else
            {
                // Cyclic content (e.g. A -> B -> C -> A): already seen, stop immediately.
                _contentAdvancePage = nil;
                _contentAdvanceAction = nil;
                _contentAdvanceContentKey = nil;
            }
        }
        else
        {
            _contentAdvancePage = nil;
            _contentAdvanceAction = nil;
            _contentAdvanceContentKey = nil;
        }
        if([@[@"unchanged", @"content_changed"] containsObject:result] && !routeFailed &&
           before.pageKey.length > 0 && action.length > 0)
        {
            NSMutableDictionary *cand = [@{
                @"before": before,
                @"action_id": action,
                @"execution_id": _planningPending[@"execution_id"] ?: @"",
                @"route_expected": expected ?: @"",
                @"route_goal": _planningPending[@"route_goal"] ?: @"",
                @"selected_at": _planningPending[@"selected_at"] ?: @0,
                @"observed_at": @(self.planningClock())
            } mutableCopy];
            if(_planningPending[@"route_edge"] != nil) cand[@"route_edge"] = _planningPending[@"route_edge"];
            _lastExternalExitCandidate = cand;
        }
        else
        {
            _lastExternalExitCandidate = nil;
        }
        _planningPending=nil;_planningObservedKey=nil;_planningObservedCount=0;_planningTotalObservations=0;
    }
}


@end
