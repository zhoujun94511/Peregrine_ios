#import "PGModel.h"
#import "PGBlockRecovery.h"
#import "PGReuseModel.h"
#import "PGRouteAction.h"
#import "PGOverlayRules.h"
#include <math.h>

static const double PGRestartDecay = 0.5;
static const NSTimeInterval PGReuseSaveInterval = 600;
static const NSUInteger PGRouteGoalProbeLimit = 512;
static const NSUInteger PGModelMaxLoopKeyEntries = 1024;
static const NSUInteger PGModelMaxSemanticEdgeEntries = 2048;
static const NSUInteger PGModelMaxRouteFailureEntries = 2048;
static const NSUInteger PGModelMaxSeenActivities = 4096;
static const NSUInteger PGModelChildReturnCooldownSteps = 64;
static const NSUInteger PGModelDismissedEntryCooldownSteps = 32;
static const NSUInteger PGModelRangeSampleLimit = 3;
static const NSUInteger PGModelMaxNavigationYieldEntries = 512;
static const NSUInteger PGModelExternalExitCooldownSteps = 256;
static const NSUInteger PGModelMaxExternalExitEntries = 256;

static void PGLRUDictSet(NSMutableDictionary *dict, NSMutableOrderedSet *order, id key, id value, NSUInteger limit)
{
    if(key == nil || value == nil) return;
    dict[key] = value;
    [order removeObject:key];
    [order addObject:key];
    while(order.count > limit)
    {
        id oldest = order.firstObject;
        [order removeObjectAtIndex:0];
        if(oldest != nil) [dict removeObjectForKey:oldest];
    }
}

static void PGLRUSetAdd(NSMutableOrderedSet *orderedSet, id value, NSUInteger limit)
{
    if(value == nil) return;
    [orderedSet removeObject:value];
    [orderedSet addObject:value];
    while(orderedSet.count > limit)
    {
        [orderedSet removeObjectAtIndex:0];
    }
}

static NSString *PGSemanticEdgeCompositeKey(NSString *loopKey, NSString *actionID)
{
    if(loopKey.length == 0 || actionID.length == 0) return @"";
    return [NSString stringWithFormat:@"%@|%@", loopKey, actionID];
}

static NSString *PGModelStripDigits(NSString *text)
{
    if(text.length == 0) return @"";
    NSMutableString *out = [NSMutableString stringWithCapacity:text.length];
    BOOL prevSpace = NO;
    for(NSUInteger i = 0; i < text.length; i++)
    {
        unichar c = [text characterAtIndex:i];
        if(c >= '0' && c <= '9') continue;
        if([NSCharacterSet.whitespaceAndNewlineCharacterSet characterIsMember:c])
        {
            if(!prevSpace && out.length > 0) [out appendString:@" "];
            prevSpace = YES;
            continue;
        }
        prevSpace = NO;
        [out appendFormat:@"%C", c];
    }
    return [[out stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] lowercaseString];
}

static NSString *PGCycleControlTag(NSString *act, PGElementNode *node)
{
    if(node == nil) return @"";
    NSString *ident = PGModelStripDigits(node.identifier ?: @"");
    NSString *label = PGModelStripDigits(node.label ?: @"");
    if(ident.length == 0 && label.length == 0) return @"";
    NSString *verb = PGModelStripDigits(act ?: @"CLICK");
    NSString *type = PGModelStripDigits(node.type ?: @"");
    return [NSString stringWithFormat:@"%@|%@|%@|%@", verb, type, ident, label];
}

static NSString *PGRouteFailureKey(NSString *fromPageKey, NSString *actionID)
{
    if([actionID isEqual:@"BACK"] && fromPageKey.length > 0)
    {
        return [NSString stringWithFormat:@"%@@BACK", fromPageKey];
    }
    return actionID ?: @"";
}

static NSString *PGPredictedEdgeKey(NSString *fromPageKey, NSString *actionID, NSString *expectedPageKey)
{
    if(fromPageKey.length == 0 || actionID.length == 0 || expectedPageKey.length == 0) return @"";
    return [NSString stringWithFormat:@"%@|%@|%@", fromPageKey, actionID, expectedPageKey];
}

static NSString *PGExternalExitKey(NSString *pageKey, NSString *actionID)
{
    if(pageKey.length == 0 || actionID.length == 0) return @"";
    return [NSString stringWithFormat:@"%@|%@", pageKey, actionID];
}

static PGElementNode *PGEnclosingCellForNode(PGElementNode *node, NSArray<PGElementNode *> *cells)
{
    if(node == nil) return nil;
    if([node.type.lowercaseString containsString:@"cell"]) return node;
    NSInteger left = node.rect.left, top = node.rect.top;
    NSInteger right = left + node.rect.width, bottom = top + node.rect.height;
    PGElementNode *best = nil;
    double smallestArea = DBL_MAX;
    for(PGElementNode *candidate in cells)
    {
        NSInteger cLeft = candidate.rect.left, cTop = candidate.rect.top;
        NSInteger cRight = cLeft + candidate.rect.width, cBottom = cTop + candidate.rect.height;
        if(left >= cLeft && top >= cTop && right <= cRight && bottom <= cBottom)
        {
            double area = (double)candidate.rect.width * (double)candidate.rect.height;
            if(area > 0 && area < smallestArea)
            {
                smallestArea = area;
                best = candidate;
            }
        }
    }
    return best;
}

static NSString *PGFamilyShapeForCell(PGElementNode *node, PGElementNode *cell)
{
    if(node == nil || cell == nil) return nil;
    NSInteger wBucket = MAX((NSInteger)(cell.rect.width / 24), 1);
    NSInteger hBucket = MAX((NSInteger)(cell.rect.height / 24), 1);
    return [NSString stringWithFormat:@"cell|%@|%ldx%ld", node.type ?: @"", (long)wBucket, (long)hBucket];
}

static NSString *PGListRowIdentityForCell(PGElementNode *node, PGElementNode *cell, NSArray<PGElementNode *> *flat)
{
    if(node == nil || cell == nil) return nil;
    NSString *raw = node.label.length > 0 ? node.label : (cell.label.length > 0 ? cell.label : nil);
    if(raw.length == 0)
    {
        for(PGElementNode *child in cell.children)
        {
            if(child.label.length > 0) { raw = child.label; break; }
        }
    }
    if(raw.length == 0)
    {
        // Flat public snapshots place row StaticTexts as top-level siblings inside cell.rect.
        NSInteger cLeft = cell.rect.left, cTop = cell.rect.top;
        NSInteger cRight = cLeft + cell.rect.width, cBottom = cTop + cell.rect.height;
        for(PGElementNode *item in flat)
        {
            if(item == cell || !item.visible || item.label.length == 0) continue;
            NSInteger iLeft = item.rect.left, iTop = item.rect.top;
            NSInteger iRight = iLeft + item.rect.width, iBottom = iTop + item.rect.height;
            if(iLeft >= cLeft && iTop >= cTop && iRight <= cRight && iBottom <= cBottom)
            {
                raw = item.label;
                break;
            }
        }
    }
    NSString *trimmed = [raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if(trimmed.length == 0 || trimmed.length > 64) return nil;
    if([trimmed rangeOfCharacterFromSet:NSCharacterSet.letterCharacterSet].location == NSNotFound) return nil;
    return [NSString stringWithFormat:@"%@|%@", cell.type ?: @"Cell", trimmed.lowercaseString];
}

@interface PGModel ()
@property (nonatomic, strong, readwrite) PGGraph *graph;
@property (nonatomic, strong, readwrite) PGOperateSelector *selector;
@property (nonatomic, assign, readwrite) NSInteger decisionCount;
@property (nonatomic, strong, nullable) PGState *previousState;
@property (nonatomic, copy, nullable) NSString *previousActionID;
@property (nonatomic, strong, nullable) PGOperate *latestOperate;
@property (nonatomic, strong) NSMutableOrderedSet<NSString *> *seenActivities;
@property (nonatomic, strong) PGCycleGuard *cycles;
@property (nonatomic, strong) PGReuseModel *reuse;
@property (nonatomic, strong) NSDate *lastReuseSave;
// Named controls of the screen currently feeding the cycle window.
@property (nonatomic, copy, nullable) NSSet<NSString *> *controlAnchor;
@property (nonatomic, copy, nullable) NSString *controlSignature;
// Cycle keys are control signatures (c:…) when a screen has enough named controls, while graph
// edges are stored under activity:hash. Avoid has to ban actions on the graph keys seen for
// those cycle keys, not on the signature itself.
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSMutableSet<NSString *> *> *graphKeysByCycle;
@end

@implementation PGModel
{
    PGExplorationStateMemory *_planningMemory;
    PGExplorationState *_planningState;
    PGState *_planningGraphState;
    NSDictionary *_planningPending;
    NSDictionary *_planningOutcome;
    NSString *_planningObservedKey;
    NSUInteger _planningObservedCount;
    NSUInteger _planningTotalObservations;
    BOOL _planningNoEffectWindow;
    PGExplorationContrast *_planningContrast;
    NSString *_planningContrastPage;
    NSMutableOrderedSet<NSString *> *_planningPreferredRequests;
    // Bounded run-local probe requests, not attempted controls or coverage.
    // Survive interruption/reentry so a protected excursion cannot rearm them.
    NSMutableSet<NSString *> *_planningSecondaryRequests;
    NSMutableArray<NSDictionary *> *_planningPointRegions;
    double _planningReward;
    BOOL _observedPlanning;
    NSString *_routeExpected;
    NSString *_routeChoiceGoal;
    NSDictionary *_routeArrivedGoal;
    NSDictionary *_routeChoiceIntent;
    NSMutableArray<NSDictionary *> *_routeConfirmedLegs;
    BOOL _routeObservationComparable;
    // Run-local scheduling evidence, never attempted coverage or a blacklist.
    // No eviction: a full budget stops remote probes until real novelty.
    NSMutableSet<NSString *> *_routeDeferredGoals;
    NSUInteger _routeGoalProbeCount;
    // Proven ghost-frontier pages (confirmed arrival with ready_untried_actions==0
    // despite knownFrontier>0 under an unchanged available action set). Cooldown
    // survives unrelated target novelty and restarts, clearing immediately if
    // the page ever presents a ready frontier again.
    NSMutableDictionary<NSString *, NSNumber *> *_ghostFrontierStrikes;
    NSMutableDictionary<NSString *, NSString *> *_ghostFrontierAvailableSig;
    NSMutableDictionary<NSString *, NSNumber *> *_ghostFrontierCooldownUntil;
    NSMutableOrderedSet<NSString *> *_ghostFrontierOrder;
    // Persistently unreachable route goals (repeated failed route hops toward
    // the same goal, e.g. scrolled/transient states). Exponential cooldown
    // survives unrelated target novelty and restarts, clearing immediately if
    // the goal page is actually observed again.
    NSMutableDictionary<NSString *, NSNumber *> *_unreachableGoalMisses;
    NSMutableDictionary<NSString *, NSNumber *> *_unreachableGoalCooldownUntil;
    NSMutableOrderedSet<NSString *> *_unreachableGoalOrder;
    NSMutableDictionary<NSString *,NSNumber *> *_routeFailures;
    NSMutableOrderedSet<NSString *> *_routeFailureOrder;
    // A failed node route is not fresh evidence to repeat it in the same
    // ordinary context. Keep this separate from actual full-run failures.
    NSMutableOrderedSet<NSString *> *_routeDeferredActions;
    NSString *_routeDeferredPage, *_routeDeparturePage;
    NSUInteger _routeDepartureObservations;
    PGOperate *_planningCommittedOperate;
    NSString *_planningLastExecutionID;
    NSString *_planningChoicePage;
    PGState *_planningChoiceGraphState;
    PGTransition *_planningChoiceRoute;
    NSTimeInterval _planningChoiceStartedAt;
    // Retain only this fact through identity loss so Feedback can cancel the
    // waiting choice. It grants neither an origin nor permission to execute.
    BOOL _planningChoiceHadOrigin;
    NSUInteger _stagnantAttempts, _explorationEscapeStage, _explorationRestartCooldown, _consecutiveCycleRestarts;
    NSMutableOrderedSet<NSString *> *_revisitHistory;
    PGOperate *_explorationEscape;
    NSString *_newPlanningPage;
    BOOL _explorationExhausted;
    NSString *_explorationExhaustionReason;
    BOOL _planningChoiceExhaustedBack, _unproductiveFrontierBack;
    NSString *_frontierBackExecutionID, *_frontierBackOriginPage;
    BOOL _frontierBackObservedUnchanged;
    NSUInteger _frontierBackPreparationRefusals;
    NSString *_frontierBackRefusalPage;
    BOOL _frontierBackRecoveryNoRestart;
    // Bounded run-local input effects, not another navigation graph. Retain
    // only semantic hashes/recipes, never source nodes or coordinates.
    NSMutableArray<NSMutableDictionary *> *_inputWitnesses;
    NSDictionary *_inputWitnessCandidate, *_inputChoiceContext, *_inputChoiceRestore;
    NSString *_inputChoiceTarget, *_inputChoiceValue;
    NSMutableSet<NSString *> *_inputRestoreRequests;
    NSUInteger _inputRestoreConfirmedObservations;
    NSString *_lastLoopKey;
    NSMutableDictionary<NSString *, NSString *> *_loopKeyByPageKey;
    NSMutableOrderedSet<NSString *> *_loopKeyOrder;
    NSMutableDictionary<NSString *, NSString *> *_semanticEdgeByActionID;
    NSMutableOrderedSet<NSString *> *_semanticEdgeOrder;
    NSString *_inputRestoreContinuationPage, *_inputRestoreContinuationValue;
    NSMutableDictionary<NSString *, NSMutableSet<NSString *> *> *_planningPaginationScrolls;
    // Per-predicted-edge 3-state retry (0=NoMiss, 1=RetryAvailable, 2=RetrySpent),
    // auto-cleared when any navigation confirms that exact edge.
    NSMutableDictionary<NSString *, NSNumber *> *_missedReplayEdges;
    NSMutableOrderedSet<NSString *> *_missedReplayOrder;
    // Parent continuation after returning from a child page.
    NSString *_parentContinuationPage;
    NSString *_parentContinuationExcludedAction;
    NSInteger _parentContinuationStep;
    // Immediate ping-pong return tracking for reward penalty.
    NSString *_lastDeparturePage;
    NSInteger _lastDepartureStep;
    // Dismissed panel / dead-end entry cooldown & same-family child return cooldown.
    NSDictionary *_lastForwardEntry;
    NSMutableDictionary<NSString *, NSNumber *> *_dismissedEntryCounts;
    NSMutableDictionary<NSString *, NSNumber *> *_dismissedEntryCooldownUntil;
    NSMutableOrderedSet<NSString *> *_dismissedEntryOrder;
    NSMutableOrderedSet<NSString *> *_dismissedCooldownOrder;
    NSMutableDictionary<NSString *, NSMutableDictionary *> *_familyReturnTracker;
    NSMutableOrderedSet<NSString *> *_familyReturnOrder;
    // Named list-row destination stability for fresh peer substitution.
    NSMutableDictionary<NSString *, NSMutableDictionary *> *_listRowDestinations;
    NSMutableOrderedSet<NSString *> *_listRowOrder;
    NSMutableDictionary<NSString *, NSString *> *_actionFamilyByKey;
    NSMutableDictionary<NSString *, NSString *> *_actionRowByKey;
    NSMutableDictionary<NSString *, NSString *> *_actionRangeKeyByAction;
    NSMutableDictionary<NSString *, NSString *> *_actionCycleTagByKey;
    // Range-control sample cap (Slider/PickerWheel/Stepper <= 3 samples).
    NSMutableDictionary<NSString *, NSNumber *> *_rangeSampleCounts;
    NSMutableOrderedSet<NSString *> *_rangeSampleOrder;
    // Pagination scroll evidence (NewlyVisibleCandidates).
    NSSet<NSString *> *_pendingPaginationActionIDs;
    NSString *_pendingPaginationPage;
    NSString *_pendingPaginationContentSig;
    // Replay target work attribution after a graph route arrives at its goal.
    NSString *_pendingReplayWorkGoal;
    // External-app foreground-exit attribution and cooldown blocking.
    NSMutableDictionary<NSString *, NSNumber *> *_externalExitCounts;
    NSMutableDictionary<NSString *, NSNumber *> *_externalExitCooldownUntil;
    NSMutableOrderedSet<NSString *> *_externalExitOrder;
    NSDictionary *_lastExternalExitCandidate;
    // Seen-(pageKey, contentKey) novelty continuation for multi-step same-structure
    // wizards/onboarding/quizzes of arbitrary length: advances while each click
    // reveals genuinely unseen contentKey, and stops immediately on repeat/unchanged.
    NSString *_contentAdvancePage;
    NSString *_contentAdvanceAction;
    NSString *_contentAdvanceContentKey;
    NSMutableOrderedSet<NSString *> *_contentAdvanceSeenKeys;
}

- (BOOL)observedPlanning {return _observedPlanning;}
- (BOOL)explorationExhausted {return _explorationExhausted;}
- (NSString *)explorationExhaustionReason {return _explorationExhaustionReason;}
- (void)noteExplorationNovelty:(NSString *)kind
{
    if(_routeDeferredGoals.count)
        [self planningEvent:@{@"stage":@"route_goal",@"phase":@"released",@"reason":@"actual_novelty",
            @"novelty_kind":kind,@"goal_count":@(_routeDeferredGoals.count)}];
    [_routeDeferredGoals removeAllObjects];_routeArrivedGoal=nil;_routeGoalProbeCount=0;
    [_routeConfirmedLegs removeAllObjects];
    [self planningEvent:@{@"stage":@"novelty",@"kind":kind,@"stagnant_attempts":@(_stagnantAttempts),
        @"page_key":_planningState.pageKey ?: @""}];
    _stagnantAttempts=0;_explorationEscapeStage=0;_explorationEscape=nil;_explorationExhausted=NO;
    // Only discovering a genuinely new page resets consecutive restart backoff
    // and clears an active restart cooldown; clicking an existing edge between
    // two already-seen pages or a single target must not re-arm 8-step restarts.
    if([kind isEqual:@"page"])
    {
        _explorationRestartCooldown=0;
        _consecutiveCycleRestarts=0;
    }
    [_revisitHistory removeAllObjects];
    _unproductiveFrontierBack=NO;
    _frontierBackPreparationRefusals=0;_frontierBackRefusalPage=nil;
    _frontierBackRecoveryNoRestart=NO;
    _frontierBackExecutionID=nil;_frontierBackOriginPage=nil;_frontierBackObservedUnchanged=NO;
    _explorationExhaustionReason=nil;
}
- (PGExplorationState *)planningState {return _planningState;}
- (NSDictionary *)planningOutcome {return _planningOutcome;}
- (NSString *)pendingPlanningExecutionID {return _planningPending[@"execution_id"];}
- (void)planningEvent:(NSDictionary *)fields {if(self.planningEventHandler) self.planningEventHandler(fields);}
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
            _explorationRestartCooldown=cooldown;_explorationEscapeStage=0;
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
               ![cappedRangeActions containsObject:key] && ![cycleBlocked containsObject:key] &&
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
       _consecutiveCycleRestarts >= 1 && available.count >= 2 && _stagnantAttempts < 12)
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
            if(revisitFresh.count == 0 && revisitAll.count > 0 && _stagnantAttempts < 6)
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
        @"deferred_frontier_actions":@(knownFrontier.count-frontier.count),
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

- (instancetype)initWithAgent:(PGAgentKind)kind
{
    self = [super init];
    if(self != nil)
    {
        _graph = [[PGGraph alloc] init];
        _navigationCycleGuard = [[PGNavigationCycleGuard alloc] init];
        _planningClock=^NSTimeInterval {return NSProcessInfo.processInfo.systemUptime;};
        _selector = [[PGOperateSelector alloc] initWithKind:kind == PGAgentKindUnspecified ? PGAgentKindNStepQ : kind];
        _restartMeter = 101;
        _seenActivities = [NSMutableOrderedSet orderedSet];
        _cycles = [[PGCycleGuard alloc] init];
        _graphKeysByCycle = [NSMutableDictionary dictionary];
        _reuse = [[PGReuseModel alloc] init];
        _selector.reuseModel = _reuse;
    }
    return self;
}

- (instancetype)init
{
    return [self initWithAgent:PGAgentKindNStepQ];
}

- (PGOperate *)operateForTreeText:(NSString *)treeText activity:(NSString *)activity
{
    if(treeText.length == 0)
    {
        return [[PGOperate alloc] init];
    }
    NSArray<PGElementNode *> *nodes = [PGElementNode nodesFromResult:[self parsedTree:treeText]];
    if(nodes.count == 0)
    {
        return [[PGOperate alloc] init];
    }
    return [self operateForNodes:nodes activity:activity];
}

- (PGOperate *)operateForNodes:(NSArray<PGElementNode *> *)nodes activity:(NSString *)activity
{
    if(_observedPlanning) return [self observedOperateForNodes:nodes activity:activity];
    self.decisionCount += 1;
    BOOL created = NO;
    NSString *page = activity ?: @"";
    PGState *state = [self.graph stateForNodes:nodes activity:page created:&created];
    if(self.previousState != nil)
    {
        [self.graph addTransitionFrom:self.previousState actionID:self.previousActionID to:state];
    }
    if(page.length > 0)
    {
        PGLRUSetAdd(self.seenActivities, page, PGModelMaxSeenActivities);
    }
    self.selector.reuseModel = self.reuse;
    self.selector.seenActivities = [self.seenActivities.set copy];
    double reward = [self.selector reuseRewardForNodes:nodes stateVisits:state.visits];
    if(self.previousActionID.length > 0 && page.length > 0)
    {
        [self.reuse noteAction:self.previousActionID reachedActivity:page];
    }
    [self saveReuseIfDue];
    NSSet<NSString *> *keptControls = nil;
    NSString *controlSignature = [PGBlockRecovery controlSignatureForKeys:[PGBlockRecovery controlKeysInNodes:nodes] anchor:self.controlAnchor activity:page keptKeys:&keptControls];
    NSString *previousControls = self.controlSignature;
    BOOL sameControls = controlSignature.length > 0 && [controlSignature isEqualToString:previousControls];
    self.controlAnchor = keptControls;
    self.controlSignature = controlSignature.length > 0 ? controlSignature : nil;
    NSString *cycleKey = controlSignature.length > 0 ? controlSignature : state.key;
    // A new tree frame of the same named controls is still this screen. A different control set
    // starts the window over. Screens without enough names keep the tree key.
    BOOL enteredPage = controlSignature.length > 0 ? (previousControls.length > 0 && !sameControls) : created;
    [self rememberGraphKey:state.key forCycleKey:cycleKey];
    PGCycleEscape escape = [self.cycles noteStateKey:cycleKey created:enteredPage];
    [self forgetGraphKeysOutside:[NSSet setWithArray:self.cycles.recentStateKeys]];
    if(escape == PGCycleEscapeRestart && self.skipRestart)
    {
        escape = PGCycleEscapeBack;
    }
    double stalled = MIN(self.cycles.stepsSinceNewState / (double)15, 1.0);
    self.selector.stallExploration = 0.05 + 0.25 * stalled;
    self.selector.graphObservations = self.graph.observationCount;
    PGOperate *operate = nil;
    BOOL meterRestart = !self.skipRestart && self.decisionCount >= self.restartMeter;
    if(meterRestart || escape == PGCycleEscapeRestart)
    {
        [self.selector absorbReward:reward];
        [self.selector resetLearningWindow];
        [self.selector decayActionValues:PGRestartDecay];
        [self.selector clearBlockedActions];
        [self.cycles reset];
        if(meterRestart)
        {
            self.decisionCount = 0;
        }
        operate = [PGOperate restartWithSource:meterRestart ? @"decision_meter" : @"model_cycle"];
        if(escape == PGCycleEscapeRestart)
        {
            NSLog(@"cycle escape restart");
        }
    }
    else if(escape == PGCycleEscapeBack || escape == PGCycleEscapeCorner || escape == PGCycleEscapeDismiss)
    {
        [self.selector absorbReward:reward];
        [self.selector forgetLatestAction];
        operate = [self escapeOperate:escape nodes:nodes activity:page];
    }
    else if(escape == PGCycleEscapeAvoid)
    {
        NSSet<NSString *> *banned = [self.graph actionIDsTouchingStateKeys:[self graphKeysForCycleKeys:self.cycles.recentStateKeys]];
        operate = [self.selector operateForNodes:nodes activity:page reward:reward avoiding:banned forceRandom:YES];
    }
    else
    {
        operate = [self.selector operateForNodes:nodes activity:page reward:reward];
    }
    if(operate.act.length == 0)
    {
        operate = [[PGOperate alloc] init];
    }
    self.previousState = state;
    self.previousActionID = operate.actionID;
    self.latestOperate = operate;
    return operate;
}

- (void)rememberGraphKey:(NSString *)graphKey forCycleKey:(NSString *)cycleKey
{
    if(cycleKey.length == 0 || graphKey.length == 0)
    {
        return;
    }
    NSMutableSet<NSString *> *keys = self.graphKeysByCycle[cycleKey];
    if(keys == nil)
    {
        if(self.graphKeysByCycle.count >= 2048)
        {
            NSString *evict = self.graphKeysByCycle.allKeys.firstObject;
            if(evict != nil) [self.graphKeysByCycle removeObjectForKey:evict];
        }
        keys = [NSMutableSet set];
        self.graphKeysByCycle[cycleKey] = keys;
    }
    if(keys.count < 64)
    {
        [keys addObject:graphKey];
    }
}

- (void)forgetGraphKeysOutside:(NSSet<NSString *> *)liveCycleKeys
{
    for(NSString *cycleKey in self.graphKeysByCycle.allKeys)
    {
        if(![liveCycleKeys containsObject:cycleKey])
        {
            [self.graphKeysByCycle removeObjectForKey:cycleKey];
        }
    }
}

- (NSSet<NSString *> *)graphKeysForCycleKeys:(NSArray<NSString *> *)cycleKeys
{
    NSMutableSet<NSString *> *graphKeys = [NSMutableSet set];
    for(NSString *cycleKey in cycleKeys)
    {
        NSSet<NSString *> *mapped = self.graphKeysByCycle[cycleKey];
        if(mapped.count > 0)
        {
            [graphKeys unionSet:mapped];
        }
        else if(cycleKey.length > 0)
        {
            [graphKeys addObject:cycleKey];
        }
    }
    return graphKeys;
}

- (PGOperate *)escapeOperate:(PGCycleEscape)escape nodes:(NSArray<PGElementNode *> *)nodes activity:(NSString *)activity
{
    CGSize space = self.selector.space;
    PGOperate *operate = escape == PGCycleEscapeCorner ? [self.selector cornerOperateForNodes:nodes activity:activity] : nil;
    if(operate == nil && escape != PGCycleEscapeBack && space.width >= 2 && space.height >= 2)
    {
        operate = [[PGOperate alloc] init];
        operate.act = @"SWIPE";
        operate.rect = (PGElementRect){(NSInteger)(space.width / 2), (NSInteger)(space.height * 0.2), MAX((NSInteger)(space.width / 100), 4), (NSInteger)(space.height * 0.5)};
        operate.actionID = @"DISMISS";
    }
    if(operate == nil)
    {
        operate = [[PGOperate alloc] init];
        operate.act = @"BACK";
        operate.actionID = @"BACK";
    }
    operate.recoverySource = @"model_cycle";
    NSLog(@"cycle escape %@ %@", escape == PGCycleEscapeBack ? @"back" : (escape == PGCycleEscapeCorner ? @"corner" : @"dismiss"), operate.act);
    return operate;
}

- (void)loadReuseFromDirectory:(NSString *)directory bundleID:(NSString *)bundleID
{
    [self loadReuseFromDirectory:directory bundleID:bundleID buildVersion:nil];
}

- (void)loadReuseFromDirectory:(NSString *)directory bundleID:(NSString *)bundleID buildVersion:(NSString *)buildVersion
{
    [self.reuse loadFromDirectory:directory bundleID:bundleID buildVersion:buildVersion];
    self.selector.reuseModel = self.reuse;
    self.lastReuseSave = [NSDate date];
}

- (void)saveReuse
{
    [self.reuse save];
    self.lastReuseSave = [NSDate date];
}

- (void)saveReuseIfDue
{
    if(self.reuse.filePath.length == 0)
    {
        return;
    }
    if(self.lastReuseSave != nil && [[NSDate date] timeIntervalSinceDate:self.lastReuseSave] < PGReuseSaveInterval)
    {
        return;
    }
    [self saveReuse];
}

- (void)blacklistLastAction
{
    [self.selector blacklistActionID:_observedPlanning ? self.latestOperate.actionID : self.previousActionID];
}

- (void)discardLatestOperate
{
    if(_planningPending) [self interruptPlanning];
    if(_pendingPaginationPage.length > 0)
    {
        if(_pendingPaginationContentSig.length > 0)
        {
            [_planningPaginationScrolls[_pendingPaginationPage] removeObject:_pendingPaginationContentSig];
        }
        _pendingPaginationActionIDs = nil;
        _pendingPaginationPage = nil;
        _pendingPaginationContentSig = nil;
    }
    _pendingReplayWorkGoal = nil;
    // Preference/command handoff can discard a choice without a pending
    // receipt. It still breaks consecutive input evidence and its prefix.
    _inputWitnessCandidate=nil;_inputRestoreContinuationPage=nil;_inputRestoreContinuationValue=nil;
    [_routeConfirmedLegs removeAllObjects];_routeChoiceIntent=nil;
    if(_observedPlanning) { _routeExpected=nil;_planningChoicePage=nil;_planningChoiceGraphState=nil;_planningChoiceHadOrigin=NO; }
    self.latestOperate = nil;
    self.previousState = nil;
    self.previousActionID = nil;
    [self.selector forgetLatestAction];
}

- (void)cancelUninjectedOperate:(PGOperate *)operate
{
    if(operate != nil && operate == self.latestOperate)
        [self.selector rollbackLatestUninjectedChoice];
    [self discardLatestOperate];
}

- (void)confirmCycleRestart
{
    [self.cycles confirmRestartIssued];
    // Observed planning commits its cooldown once, from the execution receipt.
    // A lifecycle command returning is not an additional exploration result.
}

- (id)parsedTree:(NSString *)treeText
{
    NSData *data = [treeText dataUsingEncoding:NSUTF8StringEncoding];
    id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if([json isKindOfClass:[NSDictionary class]])
    {
        return ((NSDictionary *)json)[@"result"] ?: json[@"tree"] ?: @[];
    }
    if([json isKindOfClass:[NSArray class]])
    {
        return json;
    }
    return @[];
}

@end
