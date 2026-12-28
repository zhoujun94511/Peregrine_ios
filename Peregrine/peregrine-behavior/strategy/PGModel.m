#import "PGModelInternal.h"
#import "PGModel+Observation.h"
#import "PGModel+Execution.h"
#import "PGModel+Decision.h"

@implementation PGModel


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
    _stagnantAttempts=0;_explorationEscapeStage=0;_explorationEscape=nil;_explorationExhausted=NO;_cooldownRevisitCount=0;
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
