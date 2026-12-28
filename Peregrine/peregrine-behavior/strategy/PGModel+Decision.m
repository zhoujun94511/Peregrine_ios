#import "PGModel+Decision.h"
#import "PGModelInternal.h"

@implementation PGModel (Decision)

- (PGOperate *)observedOperateForNodes:(NSArray<PGElementNode *> *)nodes activity:(NSString *)activity
{
    _inputChoiceContext=nil;_inputChoiceTarget=nil;_inputChoiceValue=nil;_inputChoiceRestore=nil;
    if(_planningState==nil)
    {
        // Pixel/unknown sources keep their existing guarded exploration path,
        // without producing semantic graph edges or frontier claims.
        // An unverified input has no reward. Even zero would train the previous
        // pixel choice; retain learned values while breaking that learning gap.
        [self.selector resetLearningWindow];
        PGOperate *fallback=[self.selector operateForNodes:nodes activity:activity reward:0];
        _planningChoiceHadOrigin=NO;self.latestOperate=fallback;return fallback;
    }
    if(_planningPending != nil || _inputWitnessCandidate != nil) return [PGOperate new]; // Next observation, no choice/visit; candidates expire on that frame.
    self.selector.planningRouteAction=nil;self.selector.planningPreferredActionIDs=nil;self.selector.planningPointPressures=nil;self.selector.planningSecondaryGesture=nil;_routeExpected=nil;_routeChoiceGoal=nil;
    _routeChoiceIntent=nil;
    _planningChoiceRoute=nil;
    if(self.latestOperate!=nil && self.latestOperate!=_planningCommittedOperate)
        [self.selector rollbackLatestUninjectedChoice];
    self.decisionCount++;
    NSMutableSet *available=[[self.selector availableActionIDsForNodes:nodes activity:activity] mutableCopy];
    NSMutableSet *discovered=[[self.selector discoveredActionIDsForNodes:nodes activity:activity] mutableCopy];
    // A confirmed safe Back is a navigation capability even when it is not a
    // visible node. It has already been attempted, so cannot create a frontier.
    NSArray<PGTransition *> *outgoing = [self.graph transitionsFromState:_planningGraphState];
    for(PGTransition *edge in outgoing)
        if([edge.actionID isEqual:@"BACK"])
        { [available addObject:@"BACK"];[discovered addObject:@"BACK"];break; }
    [self.graph noteAvailableActionIDs:discovered forState:_planningGraphState];
    NSSet *knownFrontier=[self.graph unexploredActionIDsForState:_planningGraphState];
    NSMutableSet *frontier=[knownFrontier mutableCopy];[frontier intersectSet:available];
    NSArray<PGElementNode *> *flatNodes = [PGElementNode flattenedNodes:nodes];
    // Shallow-verify-and-exit for legal/policy WebViews: verify the page opens
    // without following EULA/privacy footer links or OCR prose lines, and prefer
    // an explicit top-bar close/done/back button if present.
    if(activity.length > 0)
    {
        NSString *lowerAct = activity.lowercaseString;
        BOOL isLegalDoc = [lowerAct containsString:@"privacy"] || [lowerAct containsString:@"terms"] ||
            [lowerAct containsString:@"eula"] || [lowerAct containsString:@"legal"] ||
            [lowerAct containsString:@"conditions d"] || [lowerAct containsString:@"politique de confidentialit"] ||
            [lowerAct containsString:@"license"] || [lowerAct containsString:@"cookie"] ||
            [lowerAct containsString:@"隐私"] || [lowerAct containsString:@"条款"] || [lowerAct containsString:@"协议"];
        if(isLegalDoc)
        {
            NSMutableSet<NSString *> *linkKeys = [NSMutableSet set];
            NSMutableSet<NSString *> *ocrProseKeys = [NSMutableSet set];
            NSString *topExitKey = nil;
            for(PGElementNode *node in flatNodes)
            {
                if(!node.visible) continue;
                NSString *k = [_planningState actionKeyForNode:node];
                if(k.length == 0) continue;
                if([node.type isEqual:@"Link"])
                {
                    [linkKeys addObject:k];
                }
                else if([node.type isEqual:@"ocr-text"] || [node.type isEqual:@"ocr-button"])
                {
                    [ocrProseKeys addObject:k];
                }
                if(topExitKey == nil && node.rect.top <= 110 && [available containsObject:k])
                {
                    NSString *idLower = (node.identifier ?: @"").lowercaseString;
                    if([PGOverlayRules textIsBackAction:node.label] ||
                       [idLower containsString:@"close"] || [idLower containsString:@"done"] ||
                       [idLower containsString:@"back"] || [idLower containsString:@"dismiss"])
                    {
                        topExitKey = k;
                    }
                }
            }
            if(linkKeys.count >= 4)
            {
                [frontier minusSet:linkKeys];
            }
            if(ocrProseKeys.count > 0)
            {
                [frontier minusSet:ocrProseKeys];
            }
            if(frontier.count == 0 && topExitKey.length > 0)
            {
                [frontier addObject:topExitKey];
            }
        }
    }
    NSMutableDictionary<NSString *, NSString *> *actionCycleTags = [NSMutableDictionary dictionary];
    for(PGElementNode *node in flatNodes)
    {
        NSString *key = [_planningState actionKeyForNode:node];
        if(key.length == 0 || ![available containsObject:key]) continue;
        NSString *cTag = PGCycleControlTag([self.selector primaryActForNode:node], node);
        if(cTag.length > 0) actionCycleTags[key] = cTag;
    }
    _actionCycleTagByKey = actionCycleTags;
    NSMutableSet<NSString *> *externalExitBlocked = [NSMutableSet set];
    if(_externalExitCooldownUntil.count > 0 && _planningState.pageKey.length > 0)
    {
        for(NSString *actionID in available)
        {
            NSString *extKey = PGExternalExitKey(_planningState.pageKey, actionID);
            if(_externalExitCooldownUntil[extKey].integerValue > self.decisionCount)
            {
                [externalExitBlocked addObject:actionID];
            }
        }
        if(externalExitBlocked.count > 0)
        {
            [frontier minusSet:externalExitBlocked];
        }
    }
    NSMutableSet<NSString *> *cycleBlocked=[NSMutableSet set];
    if(_navigationCycleGuard.blockedPhysicalEdges.count > 0 || _navigationCycleGuard.blockedSemanticEdges.count > 0)
    {
        NSString *currentLoopKey = [PGNavigationCycleGuard navigationLoopKeyForNodes:nodes activity:activity];
        NSSet<NSString *> *blockedSem = _navigationCycleGuard.blockedSemanticEdges;
        NSString *loopPrefix = currentLoopKey.length > 0 ? [NSString stringWithFormat:@"%@->", currentLoopKey] : nil;
        for(NSString *actionID in available)
        {
            NSString *compositeKey = PGSemanticEdgeCompositeKey(currentLoopKey, actionID);
            NSString *knownSem = compositeKey.length > 0 ? _semanticEdgeByActionID[compositeKey] : nil;
            if([_navigationCycleGuard isPhysicalEdgeBlocked:actionID semanticEdge:knownSem])
            {
                [cycleBlocked addObject:actionID];
                continue;
            }
            NSString *cTag = actionCycleTags[actionID];
            if(cTag.length > 0 && loopPrefix != nil && blockedSem.count > 0)
            {
                NSString *tagSuffix = [NSString stringWithFormat:@"|%@", cTag];
                for(NSString *sem in blockedSem)
                {
                    if([sem hasPrefix:loopPrefix] && [sem hasSuffix:tagSuffix])
                    {
                        [cycleBlocked addObject:actionID];
                        break;
                    }
                }
            }
        }
        if(currentLoopKey.length > 0 && blockedSem.count > 0)
        {
            for(PGTransition *edge in outgoing)
            {
                if(![available containsObject:edge.actionID]) continue;
                NSString *toLoop = _loopKeyByPageKey[edge.to.key];
                if(toLoop.length == 0) continue;
                NSString *tag = actionCycleTags[edge.actionID].length > 0 ? actionCycleTags[edge.actionID] : edge.routeAction.act;
                NSString *semEdge = [PGNavigationCycleGuard semanticEdgeKeyFromLoop:currentLoopKey toLoop:toLoop actionTag:tag];
                if([_navigationCycleGuard isPhysicalEdgeBlocked:edge.actionID semanticEdge:semEdge])
                {
                    [cycleBlocked addObject:edge.actionID];
                }
            }
        }
        if(cycleBlocked.count > 0)
        {
            [frontier minusSet:cycleBlocked];
            [self planningEvent:@{@"stage":@"navigation_cycle_filtered",@"blocked_count":@(cycleBlocked.count)}];
        }
    }
    if(self.selector.primaryFrontierActions && _planningState.valuesKnown)
        for(NSMutableDictionary *w in _inputWitnesses)
            if([w[@"page"] isEqual:_planningState.pageKey] && [w[@"to_value"] isEqual:_planningState.valueKey])
            {
                NSMutableSet *remaining=[NSMutableSet new];
                for(PGElementNode *node in flatNodes)
                {
                    NSString *key=[_planningState actionKeyForNode:node];
                    if(key && [knownFrontier containsObject:key] && ![PGOverlayRules textIsBackAction:node.label] && remaining.count<128)
                        [remaining addObject:key];
                }
                w[@"dependents"]=remaining;
            }
    // Build observation-local familyShape & rowIdentity maps and cooling/range sets
    // BEFORE ghost-frontier / route-goal deferral so capped range/emoticon actions
    // cannot masquerade as a live local frontier.
    NSMutableArray<PGElementNode *> *visibleCells = [NSMutableArray array];
    for(PGElementNode *candidate in flatNodes)
    {
        if(candidate.visible && [candidate.type.lowercaseString containsString:@"cell"])
        {
            [visibleCells addObject:candidate];
        }
    }
    NSMutableDictionary<NSString *, NSString *> *actionFamilies = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSString *> *actionRows = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSString *> *actionRanges = [NSMutableDictionary dictionary];
    NSMutableSet<NSString *> *coolingActions = [NSMutableSet set];
    NSMutableSet<NSString *> *staleListRowActions = [NSMutableSet set];
    NSMutableSet<NSString *> *cappedRangeActions = [NSMutableSet set];
    NSMutableSet<NSString *> *bottomBarActions = [NSMutableSet set];
    CGSize selectorSpace = self.selector.space;
    NSString *currentPageKey = _planningState.pageKey ?: @"";
    for(PGElementNode *node in flatNodes)
    {
        NSString *key = [_planningState actionKeyForNode:node];
        if(key.length == 0 || ![available containsObject:key]) continue;
        PGElementNode *enclosingCell = visibleCells.count > 0 ? PGEnclosingCellForNode(node, visibleCells) : nil;
        NSString *fam = PGFamilyShapeForCell(node, enclosingCell);
        if(fam.length > 0) actionFamilies[key] = fam;
        NSString *rowID = PGListRowIdentityForCell(node, enclosingCell, flatNodes);
        if(rowID.length > 0) actionRows[key] = rowID;
        NSString *entryKey = [NSString stringWithFormat:@"%@|%@", currentPageKey, key];
        if(_dismissedEntryCooldownUntil[entryKey].integerValue > self.decisionCount)
        {
            [coolingActions addObject:key];
        }
        if(fam.length > 0 && _familyReturnTracker.count > 0)
        {
            NSString *prefix = [NSString stringWithFormat:@"%@|%@|", currentPageKey, fam];
            for(NSString *famKey in _familyReturnTracker)
            {
                if([famKey hasPrefix:prefix] && [_familyReturnTracker[famKey][@"cooldown_until"] integerValue] > self.decisionCount)
                {
                    [coolingActions addObject:key];
                    break;
                }
            }
        }
        if(rowID.length > 0 && _listRowDestinations.count > 0)
        {
            NSString *rowKey = [NSString stringWithFormat:@"%@|%@", currentPageKey, rowID];
            NSDictionary *rowRec = _listRowDestinations[rowKey];
            if(rowRec != nil && ![rowRec[@"mixed"] boolValue] && [rowRec[@"count"] unsignedIntegerValue] >= 2 &&
               [self.seenActivities containsObject:rowRec[@"destination"]])
            {
                [staleListRowActions addObject:key];
            }
        }
        if([self.selector isRangeControlNode:node])
        {
            NSString *probeAnchor = [_planningState secondaryProbeKeyForNode:node] ?: key;
            NSString *rangeBucket = [NSString stringWithFormat:@"%@|%@", currentPageKey, probeAnchor];
            actionRanges[key] = rangeBucket;
            if(_rangeSampleCounts[rangeBucket].unsignedIntegerValue >= PGModelRangeSampleLimit)
            {
                [cappedRangeActions addObject:key];
            }
        }
        else
        {
            // Cap repetitive emoji/emoticon/sticker tray taps (e.g. ZHEmoticon expression_*.png) at 3 per page.
            NSString *identLow = (node.identifier ?: @"").lowercaseString;
            NSString *labelLow = (node.label ?: @"").lowercaseString;
            BOOL isEmoticon = [identLow containsString:@"emoticon"] || [identLow containsString:@"expression_"] ||
                [identLow containsString:@"sticker"] || [labelLow containsString:@"emoticon"] ||
                [labelLow containsString:@"expression_"];
            if(isEmoticon)
            {
                NSString *rangeBucket = [NSString stringWithFormat:@"%@#emoticon", currentPageKey];
                actionRanges[key] = rangeBucket;
                if(_rangeSampleCounts[rangeBucket].unsignedIntegerValue >= PGModelRangeSampleLimit)
                {
                    [cappedRangeActions addObject:key];
                }
            }
        }
        if(enclosingCell == nil && selectorSpace.height > 0 &&
           node.rect.top >= selectorSpace.height * 0.84 &&
           node.rect.height <= 72 && ![[self.selector primaryActForNode:node] isEqual:@"TYPE"])
        {
            [bottomBarActions addObject:key];
        }
    }
    _actionFamilyByKey = actionFamilies;
    _actionRowByKey = actionRows;
    _actionRangeKeyByAction = actionRanges;
    // Range / emoticon controls that have exhausted their 3-sample cap leave local frontier
    // unconditionally so Stepper/Picker/Slider/emoticon trays cannot loop infinitely or hide ghost frontiers.
    if(cappedRangeActions.count > 0 && frontier.count > 0)
    {
        [frontier minusSet:cappedRangeActions];
    }
    NSDictionary *inputRestoration=[self inputRestorationForNodes:nodes available:available frontier:frontier];
    if(frontier.count)
    {
        if([_routeDeferredGoals containsObject:_planningState.pageKey])
        {
            [_routeDeferredGoals removeObject:_planningState.pageKey];
            [self planningEvent:@{@"stage":@"route_goal",@"phase":@"released",@"reason":@"fresh_local_frontier",
                @"page_key":_planningState.pageKey,@"ready_untried_actions":@(frontier.count)}];
        }
        if(_ghostFrontierStrikes[_planningState.pageKey] != nil || _ghostFrontierCooldownUntil[_planningState.pageKey] != nil)
        {
            [_ghostFrontierStrikes removeObjectForKey:_planningState.pageKey];
            [_ghostFrontierAvailableSig removeObjectForKey:_planningState.pageKey];
            [_ghostFrontierCooldownUntil removeObjectForKey:_planningState.pageKey];
            [_ghostFrontierOrder removeObject:_planningState.pageKey];
        }
    }
    if(_routeArrivedGoal && [_routeArrivedGoal[@"page_key"] isEqual:_planningState.pageKey])
    {
        if(!frontier.count && knownFrontier.count && _routeGoalProbeCount<PGRouteGoalProbeLimit &&
           ![_routeDeferredGoals containsObject:_planningState.pageKey])
        {
            if(_routeDeferredGoals==nil) _routeDeferredGoals=[NSMutableSet new];
            [_routeDeferredGoals addObject:_planningState.pageKey];
            _routeGoalProbeCount++;
            NSArray<NSString *> *sortedAvail = [available.allObjects sortedArrayUsingSelector:@selector(compare:)];
            NSString *availSig = [sortedAvail componentsJoinedByString:@","];
            if(_ghostFrontierStrikes == nil)
            {
                _ghostFrontierStrikes = [NSMutableDictionary dictionary];
                _ghostFrontierAvailableSig = [NSMutableDictionary dictionary];
                _ghostFrontierCooldownUntil = [NSMutableDictionary dictionary];
                _ghostFrontierOrder = [NSMutableOrderedSet orderedSet];
            }
            NSString *ghostKey = _planningState.pageKey;
            NSString *prevSig = _ghostFrontierAvailableSig[ghostKey];
            BOOL sameGhost = NO;
            if(prevSig != nil)
            {
                if([prevSig isEqualToString:availSig]) sameGhost = YES;
                else if(prevSig.length > 0 && available.count > 0)
                {
                    NSSet<NSString *> *prevSet = [NSSet setWithArray:[prevSig componentsSeparatedByString:@","]];
                    NSUInteger inter = 0;
                    for(NSString *k in available) if([prevSet containsObject:k]) inter++;
                    NSUInteger uni = prevSet.count + available.count - inter;
                    if(uni > 0 && (double)inter / (double)uni >= 0.70) sameGhost = YES;
                }
            }
            NSUInteger strikes = sameGhost
                ? (_ghostFrontierStrikes[ghostKey].unsignedIntegerValue + 1)
                : 1;
            [_ghostFrontierOrder removeObject:ghostKey];
            [_ghostFrontierOrder addObject:ghostKey];
            _ghostFrontierStrikes[ghostKey] = @(strikes);
            _ghostFrontierAvailableSig[ghostKey] = availSig;
            NSUInteger ghostCooldown = 0;
            if(strikes >= 2)
            {
                ghostCooldown = strikes == 2 ? 32 : (strikes == 3 ? 64 : (strikes == 4 ? 128 : 256));
                _ghostFrontierCooldownUntil[ghostKey] = @(self.decisionCount + (NSInteger)ghostCooldown);
            }
            else
            {
                [_ghostFrontierCooldownUntil removeObjectForKey:ghostKey];
            }
            while(_ghostFrontierOrder.count > PGModelMaxNavigationYieldEntries)
            {
                NSString *evicted = _ghostFrontierOrder.firstObject;
                [_ghostFrontierOrder removeObjectAtIndex:0];
                if(evicted != nil)
                {
                    [_ghostFrontierStrikes removeObjectForKey:evicted];
                    [_ghostFrontierAvailableSig removeObjectForKey:evicted];
                    [_ghostFrontierCooldownUntil removeObjectForKey:evicted];
                }
            }
            [self planningEvent:@{@"stage":@"route_goal",@"phase":@"deferred",@"reason":@"confirmed_arrival_without_ready_frontier",
                @"page_key":_planningState.pageKey,@"execution_id":_routeArrivedGoal[@"execution_id"],
                @"untried_actions":@(knownFrontier.count),@"ready_untried_actions":@0,@"goal_count":@(_routeDeferredGoals.count),
                @"probe_count":@(_routeGoalProbeCount),@"ghost_strikes":@(strikes),@"ghost_cooldown_steps":@(ghostCooldown),
                @"attempt_recorded":@NO}];
        }
        _routeArrivedGoal=nil;
    }
    NSMutableSet *preferred=[[_planningState newlyObservedActionIDsComparedWithContrast:_planningContrast] mutableCopy];
    [preferred intersectSet:frontier];
    [preferred minusSet:[NSSet setWithArray:_planningPreferredRequests.array ?: @[]]];
    // At capacity, resume ordinary ranking for the rest of this run. Evicting
    // history would recharge exclusive priority and could starve old frontiers.
    if(_planningPreferredRequests.count>=512) [preferred removeAllObjects];
    // Soft-apply cooling / freshListPeer deferrals to local frontier
    // only when other untried controls remain, so we never falsely exhaust.
    if(frontier.count > 1)
    {
        NSMutableSet<NSString *> *softDeferred = [NSMutableSet set];
        [softDeferred unionSet:coolingActions];
        [softDeferred unionSet:staleListRowActions];
        NSUInteger triedOnPage = available.count > frontier.count ? (available.count - frontier.count) : 0;
        if(self.selector.target.length == 0 && bottomBarActions.count >= 3 &&
           triedOnPage < 4 && coolingActions.count == 0 && staleListRowActions.count == 0)
        {
            [softDeferred unionSet:bottomBarActions];
        }
        if(softDeferred.count > 0)
        {
            NSMutableSet<NSString *> *remaining = [frontier mutableCopy];
            [remaining minusSet:softDeferred];
            if(remaining.count > 0)
            {
                frontier = remaining;
                [preferred intersectSet:frontier];
            }
        }
    }
    // Parent continuation: upon returning to a parent page that still has untried
    // work, prefer continuing its remaining controls over re-entering the same child.
    // Do not clear here before readiness/injection; notePlanningExecution clears it.
    if(frontier.count > 1 && _parentContinuationPage.length > 0 &&
       [_parentContinuationPage isEqual:currentPageKey] &&
       (self.decisionCount - _parentContinuationStep) <= 16)
    {
        if(preferred.count == 0 && _parentContinuationExcludedAction.length > 0 &&
           [frontier containsObject:_parentContinuationExcludedAction])
        {
            NSMutableSet<NSString *> *cont = [frontier mutableCopy];
            [cont removeObject:_parentContinuationExcludedAction];
            if(cont.count > 0) preferred = cont;
        }
    }
    NSString *mode=@"frontier";
    NSUInteger routeHops=0;double routeCost=0;NSUInteger routePass=0;
    NSMutableSet *routeAvailable=[available mutableCopy];
    if(cycleBlocked.count > 0) [routeAvailable minusSet:cycleBlocked];
    if(externalExitBlocked.count > 0) [routeAvailable minusSet:externalExitBlocked];
    if([_routeDeferredPage isEqual:_planningState.pageKey])
        [routeAvailable minusSet:[NSSet setWithArray:_routeDeferredActions.array]];
    if(frontier.count && inputRestoration)
    {[self prepareInputRestoration:inputRestoration];mode=@"input_restore";}
    else if(frontier.count)
    {
        self.selector.planningActionIDs=frontier;self.selector.planningPreferredActionIDs=preferred;
        if(_planningPointRegions.count) self.selector.planningPointPressures=[_planningState pointPressuresForRecentRegions:_planningPointRegions];
    }
    else
    {
        NSMutableSet *hardFailed=[NSMutableSet setWithSet:cycleBlocked];
        if(externalExitBlocked.count > 0) [hardFailed unionSet:externalExitBlocked];
        if(_externalExitCooldownUntil.count > 0)
        {
            for(PGTransition *graphEdge in self.graph.transitions)
            {
                if(graphEdge.from.key.length == 0 || graphEdge.actionID.length == 0 || graphEdge.to.key.length == 0) continue;
                NSString *extKey = PGExternalExitKey(graphEdge.from.key, graphEdge.actionID);
                if(_externalExitCooldownUntil[extKey].integerValue > self.decisionCount)
                {
                    [hardFailed addObject:PGPredictedEdgeKey(graphEdge.from.key, graphEdge.actionID, graphEdge.to.key)];
                }
            }
        }
        // Propagate global PGNavigationCycleGuard circuit-broken edges into
        // multi-hop PGGraph routing so page A cannot plan a route through a
        // blocked exit on page B only to bounce back upon arriving at B.
        NSSet<NSString *> *globalBlockedPhysical = _navigationCycleGuard.blockedPhysicalEdges;
        NSSet<NSString *> *globalBlockedSemantic = _navigationCycleGuard.blockedSemanticEdges;
        if(globalBlockedPhysical.count > 0)
        {
            [hardFailed unionSet:globalBlockedPhysical];
        }
        if(globalBlockedSemantic.count > 0)
        {
            for(PGTransition *graphEdge in self.graph.transitions)
            {
                if(graphEdge.actionID.length == 0 || graphEdge.from.key.length == 0 || graphEdge.to.key.length == 0) continue;
                NSString *fromLoop = _loopKeyByPageKey[graphEdge.from.key];
                NSString *toLoop = _loopKeyByPageKey[graphEdge.to.key];
                if(fromLoop.length == 0 || toLoop.length == 0) continue;
                NSString *compositeKey = PGSemanticEdgeCompositeKey(fromLoop, graphEdge.actionID);
                NSString *knownSem = compositeKey.length > 0 ? _semanticEdgeByActionID[compositeKey] : nil;
                NSString *fallbackSem = knownSem ?: [PGNavigationCycleGuard semanticEdgeKeyFromLoop:fromLoop toLoop:toLoop actionTag:graphEdge.routeAction.act];
                if([_navigationCycleGuard isPhysicalEdgeBlocked:graphEdge.actionID semanticEdge:fallbackSem])
                {
                    [hardFailed addObject:[NSString stringWithFormat:@"%@|%@|%@", graphEdge.from.key, graphEdge.actionID, graphEdge.to.key]];
                }
            }
        }
        NSMutableSet<NSString *> *effectiveDeferredGoals = _routeDeferredGoals != nil
            ? [_routeDeferredGoals mutableCopy]
            : [NSMutableSet set];
        if(_ghostFrontierCooldownUntil.count > 0)
        {
            for(NSString *ghostPageKey in _ghostFrontierCooldownUntil)
            {
                if(_ghostFrontierCooldownUntil[ghostPageKey].integerValue > self.decisionCount)
                {
                    [effectiveDeferredGoals addObject:ghostPageKey];
                }
            }
        }
        if(_unreachableGoalCooldownUntil.count > 0)
        {
            for(NSString *unreachableKey in _unreachableGoalCooldownUntil)
            {
                if(_unreachableGoalCooldownUntil[unreachableKey].integerValue > self.decisionCount)
                {
                    [effectiveDeferredGoals addObject:unreachableKey];
                }
            }
        }
        NSMutableSet *retryAvailableFailed=[NSMutableSet set];
        BOOL deferLocalBackInPass1 = NO;
        NSString *localBackKey = PGRouteFailureKey(_planningState.pageKey, @"BACK");
        for(NSString *key in _routeFailures)
        {
            NSUInteger count = [_routeFailures[key] unsignedIntegerValue];
            if(count >= 2)
            {
                if([key isEqual:localBackKey]) [routeAvailable removeObject:@"BACK"];
                [hardFailed addObject:key];
            }
            else if(count == 1)
            {
                if([key isEqual:localBackKey]) deferLocalBackInPass1 = YES;
                [retryAvailableFailed addObject:key];
            }
        }
        for(NSString *edgeKey in _missedReplayEdges)
        {
            NSUInteger state = _missedReplayEdges[edgeKey].unsignedIntegerValue;
            if(state >= 2) [hardFailed addObject:edgeKey];
            else if(state == 1) [retryAvailableFailed addObject:edgeKey];
        }
        // 3-pass progressive frontier routing:
        // Pass 1: avoid hardFailed, retryAvailableFailed (including 1-miss @BACK and predicted edges), and coolingActions.
        // Pass 2: allow single-retry edges (retryAvailableFailed), still avoid coolingActions.
        // Pass 3: allow coolingActions as final fallback before exhaustion.
        NSMutableSet *pass1FirstActions = routeAvailable;
        if(deferLocalBackInPass1 && [routeAvailable containsObject:@"BACK"])
        {
            pass1FirstActions = [routeAvailable mutableCopy];
            [pass1FirstActions removeObject:@"BACK"];
        }
        NSMutableSet *pass1Avoid = [hardFailed mutableCopy];
        [pass1Avoid unionSet:retryAvailableFailed];
        [pass1Avoid unionSet:coolingActions];
        NSMutableSet *pass2Avoid = [hardFailed mutableCopy];
        [pass2Avoid unionSet:coolingActions];
        NSMutableSet *failed = pass1Avoid;
        NSArray *route = nil;
        if(_routeGoalProbeCount < PGRouteGoalProbeLimit)
        {
            route = [self.graph routeToUnexploredStateFrom:_planningGraphState
                avoidingActionIDs:pass1Avoid availableFirstActionIDs:pass1FirstActions deferringGoalStateKeys:effectiveDeferredGoals];
            if(route.count > 0) { routePass = 1; failed = pass1Avoid; }
            if(route.count == 0 && (retryAvailableFailed.count > 0 || deferLocalBackInPass1))
            {
                route = [self.graph routeToUnexploredStateFrom:_planningGraphState
                    avoidingActionIDs:pass2Avoid availableFirstActionIDs:routeAvailable deferringGoalStateKeys:effectiveDeferredGoals];
                if(route.count > 0) { routePass = 2; failed = pass2Avoid; }
            }
            if(route.count == 0 && coolingActions.count > 0)
            {
                route = [self.graph routeToUnexploredStateFrom:_planningGraphState
                    avoidingActionIDs:hardFailed availableFirstActionIDs:routeAvailable deferringGoalStateKeys:effectiveDeferredGoals];
                if(route.count > 0) { routePass = 3; failed = hardFailed; }
            }
        }
        // At most 16 retained successful intents can match. Check other first
        // hops toward the same goal before deferring that goal. These pure
        // queries never count as attempts or penalize a delivered edge.
        NSMutableDictionary<NSString *,NSMutableSet<PGTransition *> *> *cycleFirstHops=[NSMutableDictionary new];
        for(NSUInteger i=0;route.count && i<16;i++)
        {
            NSDictionary *intent=[self routeIntentForRoute:route available:available nodes:nodes];
            NSDictionary *closed=[self closedRouteForIntent:intent];
            if(closed==nil) {_routeChoiceIntent=intent;break;}
            NSString *goal=intent[@"goal"];
            NSMutableSet *blocked=cycleFirstHops[goal];
            if(blocked==nil) {blocked=[NSMutableSet new];cycleFirstHops[goal]=blocked;}
            [blocked addObject:route.firstObject];
            NSArray *alternate=[self.graph routeToUnexploredStateFrom:_planningGraphState
                avoidingActionIDs:failed availableFirstActionIDs:routeAvailable deferringGoalStateKeys:effectiveDeferredGoals
                seekingGoalStateKey:goal avoidingFirstTransitions:blocked];
            if(alternate.count)
            {
                [self planningEvent:@{@"stage":@"route_cycle",@"phase":@"alternative_first_hop",@"page_key":_planningState.pageKey,
                    @"goal":goal,@"repeated_action_id":intent[@"action"],@"alternate_action_id":((PGTransition *)alternate.firstObject).actionID,
                    @"alternate_expected":((PGTransition *)alternate.firstObject).to.key,
                    @"alternate_action_type":((PGTransition *)alternate.firstObject).routeAction.act ?: @"",
                    @"first_execution_id":closed[@"execution_id"],@"attempt_recorded":@NO}];
                route=alternate;continue;
            }
            if(_routeDeferredGoals==nil) _routeDeferredGoals=[NSMutableSet new];
            [_routeDeferredGoals addObject:goal];
            [effectiveDeferredGoals addObject:goal];
            _routeGoalProbeCount++;
            [self planningEvent:@{@"stage":@"route_goal",@"phase":@"deferred",@"reason":@"confirmed_route_cycle",
                @"page_key":_planningState.pageKey,@"goal":goal,@"route_expected":intent[@"expected"],@"action_id":intent[@"action"],
                @"first_execution_id":closed[@"execution_id"],@"last_execution_id":_routeConfirmedLegs.lastObject[@"execution_id"],
                @"confirmed_leg_count":@(_routeConfirmedLegs.count),@"goal_count":@(_routeDeferredGoals.count),
                @"probe_count":@(_routeGoalProbeCount),@"attempt_recorded":@NO}];
            route=_routeGoalProbeCount>=PGRouteGoalProbeLimit ? nil : [self.graph routeToUnexploredStateFrom:_planningGraphState
                avoidingActionIDs:failed availableFirstActionIDs:routeAvailable deferringGoalStateKeys:effectiveDeferredGoals];
        }
        PGTransition *edge=route.firstObject;
        if(edge!=nil && [available containsObject:edge.actionID] && [_routeFailures[PGRouteFailureKey(_planningState.pageKey, edge.actionID)] unsignedIntegerValue]<2)
        {self.selector.planningActionIDs=[NSSet setWithObject:edge.actionID];self.selector.planningRouteAction=edge.routeAction;
            _routeExpected=edge.to.key;_planningChoiceRoute=edge;mode=@"route";
            _routeChoiceGoal=((PGTransition *)route.lastObject).to.key;
            routeHops=route.count;for(PGTransition *step in route) routeCost+=step.routeCostMilliseconds;}
        else {self.selector.planningActionIDs=[NSSet set];mode=@"exhausted";}
    }
    if([mode isEqual:@"exhausted"] && _contentAdvancePage.length > 0 && _contentAdvanceAction.length > 0 &&
       [_contentAdvancePage isEqual:_planningState.pageKey] &&
       [_contentAdvanceContentKey isEqual:_planningState.contentKey] &&
       [available containsObject:_contentAdvanceAction] &&
       ![cycleBlocked containsObject:_contentAdvanceAction] &&
       ![externalExitBlocked containsObject:_contentAdvanceAction])
    {
        self.selector.planningActionIDs = [NSSet setWithObject:_contentAdvanceAction];
        mode = @"content_advance";
    }
    if([mode isEqual:@"exhausted"] && inputRestoration)
    {[self prepareInputRestoration:inputRestoration];mode=@"input_restore";}
    // Breadth first, then context-menu discovery. Never replace an untried
    // Before falling back to secondary LONG_PRESS probes, revisit, or BACK on
    // exhausted scrollable feeds/lists (either >= 3 visible cells OR a large visible
    // ScrollView/CollectionView/Table with >= 3 executable controls), allow bounded
    // SWIPE_UP / SWIPE_LEFT pagination so long SwiftUI/UIKit scroll views reveal
    // off-screen content first instead of burning _stagnantAttempts on fruitless
    // LONG_PRESS probes. Keep recoverySource empty so ordinary pagination swipes do
    // not open recovery ledger episodes.
    BOOL refusedBackForPagination = _frontierBackPreparationRefusals>=2 && [_frontierBackRefusalPage isEqual:_planningState.pageKey];
    BOOL allowPaginationPreRevisit = [mode isEqual:@"exhausted"] && _planningState.pageKey.length > 0 &&
        !_unproductiveFrontierBack && !refusedBackForPagination &&
        (_explorationRestartCooldown > 0 || _stagnantAttempts < 8);
    PGOperate *paginationOperate = nil;
    if(allowPaginationPreRevisit)
    {
        NSMutableSet<NSNumber *> *cellTops = [NSMutableSet set];
        BOOL hasLargeScrollable = NO;
        CGSize space = self.selector.space;
        for(PGElementNode *node in visibleCells)
        {
            if([node.type isEqual:@"Cell"] && node.rect.height >= 24)
                [cellTops addObject:@((NSInteger)(node.rect.top / 20))];
        }
        PGElementNode *verticalScrollTarget = nil;
        BOOL anyVerticalScrollKnownNotAtBottom = NO;
        BOOL allVerticalScrollKnownAtBottom = NO;
        PGElementNode *horizontalCarousel = nil;
        if(space.width > 0 && space.height > 0)
        {
            for(PGElementNode *node in flatNodes)
            {
                if(!node.visible || !node.scrollable) continue;
                BOOL largeVert = node.rect.height >= space.height * 0.35 && node.rect.width >= space.width * 0.50;
                if(largeVert)
                {
                    if(node.scrollAtBottom != nil)
                    {
                        if(node.scrollAtBottom.boolValue)
                        {
                            if(!anyVerticalScrollKnownNotAtBottom) allVerticalScrollKnownAtBottom = YES;
                        }
                        else
                        {
                            anyVerticalScrollKnownNotAtBottom = YES;
                            allVerticalScrollKnownAtBottom = NO;
                            if(verticalScrollTarget == nil) verticalScrollTarget = node;
                        }
                    }
                    else if(verticalScrollTarget == nil)
                    {
                        verticalScrollTarget = node;
                    }
                    if(cellTops.count < 3 && available.count >= 3 && !allVerticalScrollKnownAtBottom)
                    {
                        hasLargeScrollable = YES;
                    }
                }
                if(horizontalCarousel == nil &&
                   !(node.scrollAtRight != nil && node.scrollAtRight.boolValue) &&
                   node.rect.width >= space.width * 0.65 &&
                   node.rect.height >= 60 && node.rect.height <= space.height * 0.48)
                {
                    horizontalCarousel = node;
                }
            }
        }
        if((cellTops.count >= 3 || hasLargeScrollable) && !allVerticalScrollKnownAtBottom)
        {
            if(_planningPaginationScrolls == nil) _planningPaginationScrolls = [NSMutableDictionary dictionary];
            if(_planningPaginationScrolls[_planningState.pageKey] == nil && _planningPaginationScrolls.count >= 128)
            {
                NSString *evictKey = _planningPaginationScrolls.allKeys.firstObject;
                if(evictKey != nil) [_planningPaginationScrolls removeObjectForKey:evictKey];
            }
            NSMutableSet<NSString *> *scrolled = _planningPaginationScrolls[_planningState.pageKey];
            if(scrolled == nil) { scrolled = [NSMutableSet set]; _planningPaginationScrolls[_planningState.pageKey] = scrolled; }
            NSString *contentSig = _planningState.contentKey ?: @"";
            if(scrolled.count < 6 && ![scrolled containsObject:contentSig])
            {
                [scrolled addObject:contentSig];
                _pendingPaginationActionIDs = [discovered copy];
                _pendingPaginationPage = [_planningState.pageKey copy];
                _pendingPaginationContentSig = [contentSig copy];
                paginationOperate = [PGOperate new];
                paginationOperate.act = @"SWIPE_UP";
                paginationOperate.actionID = [NSString stringWithFormat:@"pagination:%@:%lu", _planningState.pageKey, (unsigned long)scrolled.count];
                paginationOperate.rect = verticalScrollTarget != nil
                    ? verticalScrollTarget.rect
                    : (PGElementRect){0, 0, (NSInteger)space.width, (NSInteger)space.height};
                mode = @"pagination";
            }
        }
        if(paginationOperate == nil && horizontalCarousel != nil)
        {
            if(_planningPaginationScrolls == nil) _planningPaginationScrolls = [NSMutableDictionary dictionary];
            NSString *hKey = [NSString stringWithFormat:@"horiz:%@", _planningState.pageKey];
            if(_planningPaginationScrolls[hKey] == nil && _planningPaginationScrolls.count >= 128)
            {
                NSString *evictKey = _planningPaginationScrolls.allKeys.firstObject;
                if(evictKey != nil) [_planningPaginationScrolls removeObjectForKey:evictKey];
            }
            NSMutableSet<NSString *> *hScrolled = _planningPaginationScrolls[hKey];
            if(hScrolled == nil) { hScrolled = [NSMutableSet set]; _planningPaginationScrolls[hKey] = hScrolled; }
            NSString *contentSig = _planningState.contentKey ?: @"";
            if(hScrolled.count < 3 && ![hScrolled containsObject:contentSig])
            {
                [hScrolled addObject:contentSig];
                paginationOperate = [PGOperate new];
                paginationOperate.act = @"SWIPE_LEFT";
                paginationOperate.actionID = [NSString stringWithFormat:@"pagination:horiz:%@:%lu", _planningState.pageKey, (unsigned long)hScrolled.count];
                paginationOperate.rect = horizontalCarousel.rect;
                mode = @"pagination";
            }
        }
    }
    // Secondary LONG_PRESS probes run only after primary frontier, route, AND
    // pagination are exhausted. Probe requests consume the existing no-progress
    // window; they do not earn novelty, erase a frontier, extend recovery, or
    // pretend to be learned route recipes.
    NSDictionary<NSString *,NSString *> *secondaryProbeKeys=nil;
    if(self.selector.primaryFrontierActions && [mode isEqual:@"exhausted"] &&
       _stagnantAttempts<8 && _planningSecondaryRequests.count<512)
    {
        NSMutableSet *secondary=[NSMutableSet new];
        NSMutableDictionary *probes=[NSMutableDictionary new];
        for(PGElementNode *node in flatNodes)
        {
            NSString *key=[_planningState actionKeyForNode:node];
            NSString *probe=[_planningState secondaryProbeKeyForNode:node];
            if(key && probe && [available containsObject:key] && ![externalExitBlocked containsObject:key] &&
               ![cappedRangeActions containsObject:key] &&
               ![_planningSecondaryRequests containsObject:probe] &&
               [[self.selector primaryActForNode:node] isEqual:@"CLICK"])
            {
                [secondary addObject:key];
                probes[key]=probe;
            }
        }
        if(secondary.count)
        {
            self.selector.planningActionIDs=secondary;
            self.selector.planningSecondaryGesture=@"LONG_PRESS";
            secondaryProbeKeys=probes;
            mode=@"secondary";
        }
    }
    // During restart cooldown on multi-control pages (e.g. root tab hubs),
    // avoid spamming ineffective BACK on every cooldown step; allow bounded
    // revisit of non-back, non-cycle-blocked controls (preferring TYPE inputs
    // and least-recently-revisited controls) so long runs re-enter deep flows.
    if([mode isEqual:@"exhausted"] && _explorationRestartCooldown > 0 &&
       _consecutiveCycleRestarts >= 1 && available.count >= 2 && _cooldownRevisitCount < 8)
    {
        NSMutableSet<NSString *> *revisitAll = [NSMutableSet set];
        NSMutableSet<NSString *> *revisitInputs = [NSMutableSet set];
        for(PGElementNode *node in flatNodes)
        {
            NSString *key = [_planningState actionKeyForNode:node];
            if(key.length == 0 || [key isEqual:@"BACK"] || ![available containsObject:key] ||
               [cycleBlocked containsObject:key] || [externalExitBlocked containsObject:key] ||
               [cappedRangeActions containsObject:key]) continue;
            if([PGOverlayRules textIsBackAction:node.label]) continue;
            [revisitAll addObject:key];
            if([[self.selector primaryActForNode:node] isEqual:@"TYPE"]) [revisitInputs addObject:key];
        }
        NSMutableSet<NSString *> *revisitFresh = [revisitInputs.count > 0 ? revisitInputs : revisitAll mutableCopy];
        if(_revisitHistory.count > 0)
        {
            [revisitFresh minusSet:_revisitHistory.set];
            if(revisitFresh.count == 0 && revisitInputs.count > 0)
            {
                revisitFresh = [revisitAll mutableCopy];
                [revisitFresh minusSet:_revisitHistory.set];
            }
            if(revisitFresh.count == 0 && revisitAll.count > 0 && _cooldownRevisitCount < 8)
            {
                revisitFresh = revisitAll;
            }
        }
        if(revisitFresh.count > 0)
        {
            self.selector.planningActionIDs = revisitFresh;
            mode = @"revisit";
        }
    }
    PGOperate *operate = paginationOperate ?: [self.selector operateForNodes:nodes activity:activity reward:_planningReward];
    _planningReward=0;
    if([mode isEqual:@"revisit"])
    {
        if(operate.actionID.length > 0 && ![operate.act isEqual:@"BACK"])
        {
            if(_revisitHistory == nil) _revisitHistory = [NSMutableOrderedSet orderedSet];
            PGLRUSetAdd(_revisitHistory, operate.actionID, 64);
            _cooldownRevisitCount++;
        }
        else
        {
            mode = @"exhausted";
        }
    }
    if([mode isEqual:@"input_restore"] && (![operate.act isEqual:@"TYPE"] || ![operate.actionID isEqual:_inputChoiceRestore[@"action"]]))
    {[self.selector rollbackLatestUninjectedChoice];operate=[PGOperate new];}
    if([mode isEqual:@"secondary"])
    {
        if([operate.act isEqual:@"LONG_PRESS"] && operate.actionID.length)
        {
            if(_planningSecondaryRequests==nil) _planningSecondaryRequests=[NSMutableSet new];
            NSString *probe=secondaryProbeKeys[operate.actionID];
            if(probe) [_planningSecondaryRequests addObject:probe];
        }
        else {mode=@"exhausted";self.selector.planningSecondaryGesture=nil;}
    }
    // A route to remaining work takes priority and does not recharge this
    // budget. Repeated old navigation, including a successful Back, is not
    // broader exploration. This covers any number of looping pages.
    BOOL refusedBack = _frontierBackPreparationRefusals>=2 && [_frontierBackRefusalPage isEqual:_planningState.pageKey];
    if([mode isEqual:@"exhausted"] && (_stagnantAttempts>=8 || _unproductiveFrontierBack || refusedBack) &&
       (_explorationRestartCooldown==0 || refusedBack))
    {
        [self.selector rollbackLatestUninjectedChoice];
        _routeExpected=nil;
        // Keep this ladder non-lifecycle when it starts during cooldown. Its
        // actual swipes may spend the remaining cooldown without authorizing
        // a restart in the same recovery episode.
        if(refusedBack && _explorationRestartCooldown>0) _frontierBackRecoveryNoRestart=YES;
        if(_explorationEscapeStage>=4 || (_explorationEscapeStage>=3 && (self.skipRestart || _frontierBackRecoveryNoRestart)))
        {
            _explorationExhausted=YES;operate=[PGOperate new];
            _explorationExhaustionReason=refusedBack ? @"no_reachable_frontier_back_preparation_refused" :
                (self.skipRestart ? @"no_reachable_frontier_restart_disabled" : @"restart_not_injected");
            [self planningEvent:@{@"stage":@"cycle",@"phase":@"exhausted",@"stagnant_attempts":@(_stagnantAttempts),
                @"reason":_explorationExhaustionReason,@"page_key":_planningState.pageKey}];
        }
        else
        {
            operate=_explorationEscapeStage>=3 ? [PGOperate restartWithSource:@"exploration_cycle"] : [PGOperate new];
            if(_explorationEscapeStage<3)
            {
                operate.act=@[@"SWIPE_UP",@"SWIPE_DOWN",@"BACK"][_explorationEscapeStage];
                operate.actionID=operate.act;
                operate.rect=(PGElementRect){0,0,(NSInteger)self.selector.space.width,(NSInteger)self.selector.space.height};
                operate.recoverySource=@"exploration_cycle";
            }
            _explorationEscape=operate;
            [self planningEvent:@{@"stage":@"cycle",@"phase":@"escape",@"act":operate.act ?: @"",
                @"stagnant_attempts":@(_stagnantAttempts),@"escape_stage":@(_explorationEscapeStage),@"page_key":_planningState.pageKey}];
        }
        mode=@"cycle";
    }
    operate.stateID=_planningState.pageKey;
    // Each new target gets one soft priority request, not endless priority for
    // zero-input preparation failures. Requests survive interruption/reentry;
    // they never mark attempts, remove a frontier or blacklist a target.
    BOOL preferredRequest=[mode isEqual:@"frontier"] && [preferred containsObject:operate.actionID ?: @""];
    if(preferredRequest)
    {
        if(_planningPreferredRequests==nil) _planningPreferredRequests=[NSMutableOrderedSet new];
        [_planningPreferredRequests addObject:operate.actionID];
    }
    if([operate.act isEqual:@"BACK"] && operate.recoverySource.length==0) operate.recoverySource=@"exploration_exhausted";
    self.latestOperate=operate;
    if(self.selector.primaryFrontierActions && [operate.act isEqual:@"TYPE"] && !_inputChoiceRestore && _planningState.valuesKnown)
    {
        NSUInteger matches=0;
        for(PGElementNode *node in flatNodes)
            if([[_planningState actionKeyForNode:node] isEqual:operate.actionID] && [[self.selector primaryActForNode:node] isEqual:@"TYPE"])
            {matches++;_inputChoiceTarget=[_planningState secondaryProbeKeyForNode:node];}
        if(matches==1 && _inputChoiceTarget)
        {_inputChoiceContext=[_planningState valueContextForTargetKey:_inputChoiceTarget];_inputChoiceValue=_planningState.valueKey;}
    }
    if(_pendingReplayWorkGoal.length > 0 && [_pendingReplayWorkGoal isEqual:currentPageKey])
    {
        NSString *workOutcome = [mode isEqual:@"frontier"] ? @"new_frontier" :
            ([mode isEqual:@"route"] ? @"planned" : @"repeated");
        [self planningEvent:@{@"stage":@"replay_work",@"outcome":workOutcome,
            @"goal":_pendingReplayWorkGoal,@"page_key":currentPageKey,@"mode":mode}];
        _pendingReplayWorkGoal = nil;
    }
    _planningChoiceExhaustedBack=[mode isEqual:@"exhausted"] && [operate.act isEqual:@"BACK"];
    _planningChoicePage=[_planningState.pageKey copy];
    _planningChoiceGraphState=_planningGraphState;
    _planningChoiceHadOrigin=YES;
    _planningChoiceStartedAt=self.planningClock();
    [self planningEvent:@{@"stage":@"choice",@"mode":mode,@"page_key":_planningState.pageKey,
        @"available_actions":@(available.count),@"discovered_actions":@(discovered.count),
        @"deferred_frontier_actions":@(MAX((NSInteger)0, (NSInteger)knownFrontier.count - (NSInteger)frontier.count)),
        @"new_observed_frontier_actions":@(preferred.count),@"new_observed_preferred":@(preferredRequest),
        @"new_observed_request_history":@(_planningPreferredRequests.count),
        @"point_region_history":@(_planningPointRegions.count),
        @"point_region_pressure":self.selector.planningPointPressures[operate.actionID ?: @""] ?: NSNull.null,
        @"point_region_policy":@"bounded_actual_point_frequency",
        @"secondary_gesture":self.selector.planningSecondaryGesture ?: @"",
        @"secondary_probe_requests":@(_planningSecondaryRequests.count),
        @"local_work_priority":self.selector.localWorkPriority ?: @"",
        @"local_work_priority_requests":@(self.selector.localWorkPriorityRequestCount),
        @"input_restore_requests":@(_inputRestoreRequests.count),@"input_effect_witnesses":@(_inputWitnesses.count),
        @"new_observed_preference_saturated":@(_planningPreferredRequests.count>=512),
        @"unexplored_actions":@(frontier.count),@"action_id":operate.actionID ?: @"",@"action_type":operate.act ?: @"",
        @"route_action_type":self.selector.planningRouteAction.act ?: @"",@"route_expected":_routeExpected ?: @"",
        @"route_goal":_routeChoiceGoal ?: @"",@"deferred_route_goals":@(_routeDeferredGoals.count),
        @"confirmed_route_history":@(_routeConfirmedLegs.count),@"route_intent_comparable":@(_routeChoiceIntent!=nil),
        @"route_goal_probe_count":@(_routeGoalProbeCount),@"route_goal_probe_saturated":@(_routeGoalProbeCount>=PGRouteGoalProbeLimit),
        @"eligible_route_actions":@(routeAvailable.count),@"deferred_route_actions":@(available.count-routeAvailable.count),
        @"route_hops":@(routeHops),@"route_pass":@(routePass),@"route_estimated_ms":@(routeCost),@"route_policy":@"observed_cost_reliability"}];
    return operate;
}


@end
