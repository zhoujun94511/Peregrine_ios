#import "PGOperateSelector.h"
#import "PGInputGenerator.h"
#import "PGRouteAction.h"
#import "PGActionFilter.h"
#import "PGExploreStrategy.h"
#import "PGReuseModel.h"
#import "PGGestureMix.h"
#import "PGOverlayRules.h"
#import <math.h>

static const NSInteger PGSarsaWindow = 5;
static const NSUInteger PGSelectorMaxMemoryEntries = 4096;
static const NSUInteger PGSelectorMaxBlockedActionIDs = 2048;

static uint64_t PGSplitMix64Next(uint64_t *state)
{
    uint64_t z = (*state += 0x9e3779b97f4a7c15ULL);
    z = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9ULL;
    z = (z ^ (z >> 27)) * 0x94d049bb133111ebULL;
    return z ^ (z >> 31);
}

static double PGGumbelNoiseWithUnit(double unit)
{
    if(unit < 0.001)
    {
        unit = 0.001;
    }
    return -log(-log(unit));
}

static NSString * PGNodeKey(PGElementNode *node)
{
    return [NSString stringWithFormat:@"%@|%@|%@|%@",
            node.controller ?: @"",
            node.path ?: @"",
            node.type ?: @"",
            node.identifier ?: @""];
}

static PGElementNode *PGSelectorDecorationOwner(PGElementNode *node, NSArray<PGElementNode *> *flat)
{
    if(![@[@"Image", @"Icon"] containsObject:node.type] ||
       ![node.ownership isKindOfClass:PGNodeOwnership.class]) return nil;
    PGElementNode *owner = nil;
    for(PGElementNode *candidate in flat)
    {
        if(![candidate.ownership isKindOfClass:PGNodeOwnership.class] ||
           ![node.ownership isOwnedBy:candidate.ownership]) continue;
        // Count all raw identities, including filtered/disabled duplicates.
        if(owner != nil) return nil;
        owner = candidate;
    }
    return owner != nil && [@[@"Button", @"Switch", @"Link", @"ToolbarButton", @"MenuItem"] containsObject:owner.type] ? owner : nil;
}

@interface PGActionMemory : NSObject
@property (nonatomic, assign) NSInteger visits;
@property (nonatomic, assign) double value;
@property (nonatomic, strong) NSDate *lastVisit;
@end

@implementation PGActionMemory
@end

@interface PGOperateSelector ()
@property (nonatomic, strong) NSMutableDictionary<NSString *, PGActionMemory *> *memory;
@property (nonatomic, strong) NSMutableOrderedSet<NSString *> *memoryOrder;
@property (nonatomic, assign, readwrite) NSInteger storedStepCount;
@property (nonatomic, copy) NSString *activity;
@property (nonatomic, copy) NSString *latestKey;
@property (nonatomic, strong) NSMutableOrderedSet<NSString *> *blockedActionIDs;
@property (nonatomic, strong) NSMutableArray<NSString *> *sarsaActions;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *sarsaRewards;
@property (nonatomic, copy) NSString *provisionalKey;
@property (nonatomic, strong) NSDate *provisionalLastVisit;
@property (nonatomic) BOOL learningUpdatePending;
@property (nonatomic, strong) NSMutableSet<NSString *> *localWorkPriorityRequests;
@property (nonatomic, copy, readwrite) NSString *localWorkPriority;
@property (nonatomic, assign) uint64_t rngState;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSNumber *> *stateVisitCounts;
@property (nonatomic, strong) NSMutableOrderedSet<NSString *> *stateVisitOrder;
@property (nonatomic, copy) NSString *currentStateScope;
@property (nonatomic, copy) NSString *provisionalStateScope;
@end

@implementation PGOperateSelector

- (void)setRandomSeed:(uint64_t)randomSeed
{
    _randomSeed = randomSeed;
    _rngState = randomSeed;
    if(_gestures != nil) _gestures.randomSeed = randomSeed;
}

- (void)setGestures:(PGGestureMix *)gestures
{
    _gestures = gestures;
    if(_randomSeed != 0 && _gestures != nil) _gestures.randomSeed = _randomSeed;
}

- (uint32_t)nextRandomUniform:(uint32_t)upperBound
{
    if(upperBound <= 1) return 0;
    if(_randomSeed != 0)
    {
        return (uint32_t)(PGSplitMix64Next(&_rngState) % (uint64_t)upperBound);
    }
    return arc4random_uniform(upperBound);
}

- (double)nextGumbelNoise
{
    double unit = ((double)[self nextRandomUniform:9999] + 1.0) / 10000.0;
    return PGGumbelNoiseWithUnit(unit);
}

- (instancetype)initWithKind:(PGAgentKind)kind
{
    self = [super init];
    if(self != nil)
    {
        _kind = kind == PGAgentKindUnspecified ? PGAgentKindNStepQ : kind;
        _memory = [NSMutableDictionary dictionary];
        _memoryOrder = [NSMutableOrderedSet orderedSet];
        _blockedActionIDs = [NSMutableOrderedSet orderedSet];
        _sarsaActions = [NSMutableArray array];
        _sarsaRewards = [NSMutableArray array];
        _stateVisitCounts = [NSMutableDictionary dictionary];
        _stateVisitOrder = [NSMutableOrderedSet orderedSet];
        _discount = 0.8;
        _ucbExplorationWeight = 1.5;
        _inputTexts = @[@"peregrine", @"1", @"test"];
    }
    return self;
}

- (instancetype)init
{
    return [self initWithKind:PGAgentKindNStepQ];
}

- (PGOperate *)operateForNodes:(NSArray<PGElementNode *> *)roots
                      activity:(NSString *)activity
                        reward:(double)reward
{
    return [self operateForNodes:roots activity:activity reward:reward avoiding:nil forceRandom:NO];
}

- (PGOperate *)operateForNodes:(NSArray<PGElementNode *> *)roots
                      activity:(NSString *)activity
                        reward:(double)reward
                      avoiding:(NSSet<NSString *> *)banned
                   forceRandom:(BOOL)forceRandom
{
    self.activity = activity ?: @"";
    self.currentStateScope = [self stateIDFor:roots activity:activity];
    self.provisionalStateScope = nil;
    self.localWorkPriority=nil;
    [self noteReward:reward];
    NSArray<PGElementNode *> *eligible = [self eligibleNodesIn:roots];
    if(eligible.count == 0)
    {
        [self updateSarsaBootstrappingKey:nil];
        if(!self.primaryFrontierActions)
        {
            [self blacklistActionID:self.latestKey];
        }
        self.latestKey = nil;
        return [self backOperateFor:roots activity:activity];
    }
    NSArray<PGElementNode *> *pool = [self poolFrom:eligible avoiding:banned];
    if(pool.count == 0)
    {
        [self updateSarsaBootstrappingKey:nil];
        self.latestKey = nil;
        return [self backOperateFor:roots activity:activity];
    }
    BOOL replaying=self.planningRouteAction.replayable;
    BOOL secondary=self.primaryFrontierActions && [self.planningSecondaryGesture isEqual:@"LONG_PRESS"];
    BOOL primaryFrontier=self.primaryFrontierActions && !secondary && !replaying && self.planningActionIDs.count>0;
    NSString *gesture = replaying ? self.planningRouteAction.act :
        (secondary ? @"LONG_PRESS" : (primaryFrontier ? @"CLICK" : (self.gestures != nil ? [self.gestures nextGesture] : @"CLICK")));
    BOOL spaced = self.space.width >= 2 && self.space.height >= 2;
    if(!replaying && spaced && ([gesture isEqualToString:@"SWIPE"] || [gesture isEqualToString:@"PINCH"]))
    {
        [self updateSarsaBootstrappingKey:nil];
        self.latestKey = nil;
        PGOperate *screen = [self.gestures screenOperate:gesture space:self.space];
        screen.stateID = [self stateIDFor:roots activity:activity];
        return screen;
    }
    // Soft preference must compare only candidates for this earned route.
    // Otherwise an unrelated, already-tried node can remove the requested
    // target and silently turn the route into BACK. All rejected retains the
    // route pool for normal readiness/final binding and finite cancellation.
    if(replaying && self.planningActionIDs != nil)
    {
        NSMutableArray *planned=[NSMutableArray new];
        for(PGElementNode *node in pool) if([self.planningActionIDs containsObject:[self keyForNode:node]]) [planned addObject:node];
        if(planned.count==0) {self.latestKey=nil;return [self backOperateFor:roots activity:activity];}
        pool=planned;
    }
    NSArray<PGElementNode *> *rawPool = pool;
    pool = [self preparationPool:pool gesture:gesture spaced:spaced];
    if(!replaying && self.planningActionIDs != nil)
    {
        NSMutableArray *planned=[NSMutableArray new];
        for(PGElementNode *node in pool) if([self.planningActionIDs containsObject:[self keyForNode:node]]) [planned addObject:node];
        if(planned.count==0 && rawPool != pool)
        {
            for(PGElementNode *node in rawPool) if([self.planningActionIDs containsObject:[self keyForNode:node]]) [planned addObject:node];
        }
        if(planned.count==0) {self.latestKey=nil;return [self backOperateFor:roots activity:activity];}
        pool=planned;
    }
    // Spend finite semantic local-work priority before weak spatial pressure.
    // A previous control at the same point is not evidence this new control
    // was tried. Pressure/new-control preferences still rank within the tier.
    if(primaryFrontier) pool=[self localWorkPool:pool];
    if(!replaying && self.planningPointPressures.count && [@[@"CLICK",@"DOUBLE_TAP",@"LONG_PRESS"] containsObject:gesture])
    {
        NSNumber *minimum=nil;
        for(PGElementNode *node in pool)
        {
            NSNumber *pressure=self.planningPointPressures[[self keyForNode:node]];
            if(pressure && [[self primaryActForNode:node] isEqual:@"CLICK"] &&
               (minimum==nil || [pressure compare:minimum]==NSOrderedAscending)) minimum=pressure;
        }
        if(minimum)
        {
            NSMutableArray *balanced=[NSMutableArray new];
            for(PGElementNode *node in pool)
            {
                NSNumber *pressure=self.planningPointPressures[[self keyForNode:node]];
                if(pressure==nil || ![[self primaryActForNode:node] isEqual:@"CLICK"] || [pressure isEqual:minimum]) [balanced addObject:node];
            }
            if(balanced.count) pool=balanced;
        }
    }
    if(!replaying && self.planningPreferredActionIDs.count)
    {
        NSMutableArray *preferred=[NSMutableArray new];
        for(PGElementNode *node in pool) if([self.planningPreferredActionIDs containsObject:[self keyForNode:node]]) [preferred addObject:node];
        if(preferred.count) pool=preferred;
    }
    PGElementNode *chosen = forceRandom ? pool[[self nextRandomUniform:(uint32_t)pool.count]] : [self chooseFrom:pool];
    if(self.localWorkPriority != nil)
    {
        if(self.localWorkPriorityRequests==nil) self.localWorkPriorityRequests=[NSMutableSet new];
        [self.localWorkPriorityRequests addObject:[self localWorkKey:chosen]];
    }
    NSString *key = [self keyForNode:chosen];
    [self updateSarsaBootstrappingKey:key];
    [self rememberChoice:key];
    PGOperate *operate = [PGOperate clickOnNode:chosen];
    NSString *primary = [self primaryActForNode:chosen];
    if(replaying)
    {
        [self.planningRouteAction applyToOperate:operate];
    }
    else if([primary isEqual:@"SWIPE_UP"])
    {
        operate.act = !primaryFrontier && self.gestures != nil ? [self.gestures scrollAct] : @"SWIPE_UP";
    }
    else if([primary isEqual:@"TYPE"])
    {
        operate.act = @"TYPE";
        PGInputCase *generated = self.inputGenerator != nil ? [self.inputGenerator nextCaseForNode:chosen] : nil;
        if(generated != nil)
        {
            operate.text = generated.text;
            operate.clearOnly = generated.clearOnly;
        }
        else
        {
            NSArray<NSString *> *texts = self.inputTexts.count > 0 ? self.inputTexts : @[@"peregrine"];
            operate.text = texts[[self nextRandomUniform:(uint32_t)texts.count]];
        }
    }
    else
    {
        // Keep top-bar/bottom-bar navigation chrome (tabs, FABs, back/close
        // buttons) on fast CLICK unless explicitly requested by a secondary
        // probe or forced gesture, so random gesture-mix LONG_PRESS does not
        // get frozen into PGGraph route replay recipes.
        NSString *effectiveGesture = gesture;
        BOOL hasForcedGesture = NO;
        SEL forcedSel = NSSelectorFromString(@"forcedGesture");
        if(self.gestures != nil && [self.gestures respondsToSelector:forcedSel])
        {
            id forced = [self.gestures valueForKey:@"forcedGesture"];
            hasForcedGesture = [forced isKindOfClass:[NSString class]] && [(NSString *)forced length] > 0;
        }
        if(!secondary && !hasForcedGesture &&
           [gesture isEqualToString:@"LONG_PRESS"] && spaced &&
           (chosen.rect.top >= self.space.height * 0.84 || chosen.rect.top <= 110))
        {
            effectiveGesture = @"CLICK";
        }
        [self.gestures applyGesture:effectiveGesture toOperate:operate space:self.space];
    }
    operate.stateID = [self stateIDFor:roots activity:activity];
    operate.actionID = key;
    return operate;
}

- (NSUInteger)localWorkPriorityRequestCount {return self.localWorkPriorityRequests.count;}

- (NSString *)localWorkKey:(PGElementNode *)node
{
    if(self.nodePriorityIdentity != nil) return self.nodePriorityIdentity(node);
    // A weak run-local scheduling locator only. It never replaces Model's
    // semantic action ID, binds a target, marks an attempt or creates an edge.
    if(!node.identifier.length && !node.path.length) return nil;
    return [NSString stringWithFormat:@"%@|%@",self.activity,PGNodeKey(node)];
}

- (NSInteger)localWorkRank:(PGElementNode *)node
{
    NSString *act=[self primaryActForNode:node];
    // This schedules an already-eligible input probe, not a claim its value is
    // known empty. Legacy parsing may represent an unknown value as "".
    if([act isEqual:@"TYPE"]) return 0;
    if([act isEqual:@"SWIPE_UP"]) return 2;
    if([act isEqual:@"CLICK"] && [PGOverlayRules textIsBackAction:node.label]) return 3;
    return 1;
}

- (NSArray<PGElementNode *> *)localWorkPool:(NSArray<PGElementNode *> *)pool
{
    // At most one priority request per locator, 512 for the entire run, with
    // no eviction/recharge on values, reentry, failed preparation or restart.
    // Otherwise a changing counter could forever displace scroll/return.
    if(self.localWorkPriorityRequests.count>=512 || pool.count>512) return pool;
    NSMutableDictionary<NSString *,NSNumber *> *counts=[NSMutableDictionary new];
    for(PGElementNode *node in pool)
    {
        NSString *key=[self localWorkKey:node];
        if(key) counts[key]=@([counts[key] unsignedIntegerValue]+1);
    }
    NSInteger rank=NSIntegerMax;NSMutableArray *preferred=[NSMutableArray new];
    for(PGElementNode *node in pool)
    {
        NSString *key=[self localWorkKey:node];
        if(!key || [counts[key] unsignedIntegerValue]!=1 || [self.localWorkPriorityRequests containsObject:key]) continue;
        NSInteger candidate=[self localWorkRank:node];
        if(candidate<rank) {rank=candidate;[preferred removeAllObjects];}
        if(candidate==rank) [preferred addObject:node];
    }
    if(!preferred.count) return pool;
    self.localWorkPriority=@[@"input",@"control",@"scroll",@"return"][rank];
    return preferred;
}

- (NSString *)primaryActForNode:(PGElementNode *)node
{
    NSString *type = node.type.lowercaseString ?: @"";
    if(node.scrollable || [type containsString:@"scroll"] || [type containsString:@"table"] || [type containsString:@"collection"]) return @"SWIPE_UP";
    if([type containsString:@"picker"] && ![type containsString:@"date"]) return @"SWIPE_UP";
    if([type containsString:@"field"] || [type containsString:@"textview"] || [type containsString:@"search"]) return @"TYPE";
    return @"CLICK";
}

- (BOOL)isRangeControlNode:(PGElementNode *)node
{
    NSString *type = node.type.lowercaseString ?: @"";
    return [type containsString:@"slider"] || [type containsString:@"picker"] || [type containsString:@"stepper"];
}

- (NSArray<PGElementNode *> *)preparationPool:(NSArray<PGElementNode *> *)pool gesture:(NSString *)gesture spaced:(BOOL)spaced
{
    if(self.preparationContextAvailable == nil || !self.preparationContextAvailable() || self.nodePreparationRejection == nil) return pool;
    NSTimeInterval started = NSProcessInfo.processInfo.systemUptime;
    NSMutableArray *preferred = [NSMutableArray array];
    NSMutableDictionary *reasons = [NSMutableDictionary dictionary];
    NSUInteger checked = 0;
    for(PGElementNode *node in pool)
    {
        NSString *act = self.planningRouteAction.replayable ? self.planningRouteAction.act : [self primaryActForNode:node];
        if(!self.planningRouteAction.replayable && [act isEqual:@"CLICK"] && self.gestures != nil &&
           ([@[@"DOUBLE_TAP", @"LONG_PRESS"] containsObject:gesture] || (spaced && [gesture isEqual:@"DRAG"]))) act = gesture;
        // Bound work on unusually large semantic trees. Unchecked/nonpoint
        // candidates retain original eligibility; no preview grants a tap.
        NSString *reason = nil;
        if(checked < 64 && [@[@"CLICK", @"DOUBLE_TAP", @"LONG_PRESS"] containsObject:act])
        { reason = self.nodePreparationRejection(node, act); checked++; }
        if(reason.length) reasons[reason] = @([reasons[reason] unsignedIntegerValue] + 1);
        else [preferred addObject:node];
    }
    if(reasons.count && self.preparationPreferenceHandler != nil)
        self.preparationPreferenceHandler(@{@"stage":preferred.count ? @"prioritized" : @"fallback",
            @"pool_count":@(pool.count), @"preferred_count":@(preferred.count), @"checked_count":@(checked),
            @"reason_counts":reasons, @"duration_ms":@((NSProcessInfo.processInfo.systemUptime-started)*1000)});
    return preferred.count ? preferred : pool;
}

- (BOOL)hasPreparationOpportunityForNodes:(NSArray<PGElementNode *> *)roots activity:(NSString *)activity
{
    if(self.preparationContextAvailable == nil || !self.preparationContextAvailable() || self.nodePreparationRejection == nil) return NO;
    // Pure nonpoint configurations cannot benefit from CLICK preparation.
    NSDictionary *ratios = self.gestures.ratios;
    if(self.gestures != nil && [ratios[@"SWIPE"] doubleValue] + [ratios[@"PINCH"] doubleValue] +
       [ratios[@"DRAG"] doubleValue] >= 1.0 - 1e-9) return NO;
    NSUInteger checked = 0;
    for(PGElementNode *node in [self eligibleNodesIn:roots])
    {
        if([self.blockedActionIDs containsObject:[self keyForNode:node activity:activity]]) continue;
        if(![[self primaryActForNode:node] isEqual:@"CLICK"]) continue;
        // Unknown retains one bounded selection opportunity, rather than being
        // treated as a proven rejection before the real selector runs.
        if(checked++ >= 64) return YES;
        if(self.nodePreparationRejection(node, @"CLICK") == nil) return YES;
    }
    return NO;
}

- (NSSet<NSString *> *)availableActionIDsForNodes:(NSArray<PGElementNode *> *)roots activity:(NSString *)activity
{
    self.activity=activity ?: @"";
    NSMutableSet *keys=[NSMutableSet new],*original=[NSMutableSet new];
    for(PGElementNode *node in [self poolFrom:[self eligibleNodesIn:roots] avoiding:nil])
    {
        if(self.nodeActionIdentity != nil && self.nodeActionIdentity(node).length==0) continue;
        [original addObject:[self keyForNode:node]];
        NSString *act=[self primaryActForNode:node];
        NSDictionary *ratios=self.gestures.ratios;
        BOOL nonpointOnly=self.gestures!=nil && [ratios[@"SWIPE"] doubleValue]+[ratios[@"PINCH"] doubleValue]+[ratios[@"DRAG"] doubleValue]>=1.0-1e-9;
        if(!nonpointOnly && [act isEqual:@"CLICK"] && self.preparationContextAvailable != nil && self.preparationContextAvailable() &&
           self.nodePreparationRejection != nil && self.nodePreparationRejection(node,act).length) continue;
        [keys addObject:[self keyForNode:node]];
    }
    return keys.count ? keys : original;
}

- (NSSet<NSString *> *)discoveredActionIDsForNodes:(NSArray<PGElementNode *> *)roots activity:(NSString *)activity
{
    self.activity=activity ?: @"";
    NSMutableSet *keys=[NSMutableSet new];
    for(PGElementNode *node in [self poolFrom:[self eligibleNodesIn:roots discovery:YES] avoiding:nil])
    {
        if(self.nodeActionIdentity!=nil && self.nodeActionIdentity(node).length==0) continue;
        [keys addObject:[self keyForNode:node]];
    }
    return keys;
}

- (PGOperate *)cornerOperateForNodes:(NSArray<PGElementNode *> *)roots activity:(NSString *)activity
{
    CGSize space = self.space;
    if(space.width < 2 || space.height < 2)
    {
        return nil;
    }
    PGElementNode *best = nil;
    double bestArea = 0;
    for(PGElementNode *node in [self eligibleNodesIn:roots])
    {
        PGElementRect rect = node.rect;
        double width = rect.width / space.width;
        double height = rect.height / space.height;
        double midX = (rect.left + rect.width / 2.0) / space.width;
        double midY = (rect.top + rect.height / 2.0) / space.height;
        // Status-bar items start within the top 5%.
        if(rect.top < space.height * 0.05 || width > 0.25 || height > 0.12 || midY > 0.2 || (midX > 0.25 && midX < 0.75))
        {
            continue;
        }
        double area = width * height;
        if(best == nil || area < bestArea)
        {
            best = node;
            bestArea = area;
        }
    }
    if(best == nil)
    {
        return nil;
    }
    self.activity = activity ?: @"";
    [self updateSarsaBootstrappingKey:nil];
    self.latestKey = nil;
    PGOperate *operate = [PGOperate clickOnNode:best];
    operate.stateID = [self stateIDFor:roots activity:activity];
    operate.actionID = [self keyForNode:best];
    return operate;
}

- (PGOperate *)backOperateFor:(NSArray<PGElementNode *> *)roots activity:(NSString *)activity
{
    PGOperate *back = [[PGOperate alloc] init];
    back.act = @"BACK";
    back.actionID = @"BACK";
    back.stateID = [self stateIDFor:roots activity:activity];
    return back;
}

- (NSArray<PGElementNode *> *)poolFrom:(NSArray<PGElementNode *> *)eligible avoiding:(NSSet<NSString *> *)banned
{
    NSMutableArray<PGElementNode *> *pool = [NSMutableArray array];
    for(PGElementNode *node in eligible)
    {
        NSString *key = [self keyForNode:node];
        if([self.blockedActionIDs containsObject:key] || [banned containsObject:key])
        {
            continue;
        }
        [pool addObject:node];
    }
    return pool;
}

- (void)forgetLatestAction
{
    if(self.sarsaActions.count > self.sarsaRewards.count)
    {
        [self.sarsaActions removeLastObject];
    }
    self.latestKey = nil;
    self.provisionalKey = nil;
    self.provisionalLastVisit = nil;
    self.provisionalStateScope = nil;
}

- (void)rollbackLatestUninjectedChoice
{
    if(self.provisionalKey.length > 0 && [self.provisionalKey isEqual:self.latestKey] &&
       self.sarsaActions.count > self.sarsaRewards.count)
    {
        PGActionMemory *memory = self.memory[self.provisionalKey];
        memory.visits = MAX(0, memory.visits - 1);
        memory.lastVisit = self.provisionalLastVisit;
        self.storedStepCount = MAX(0, self.storedStepCount - 1);
        if(self.provisionalStateScope.length > 0)
        {
            NSInteger prevVisits = self.stateVisitCounts[self.provisionalStateScope].integerValue;
            if(prevVisits <= 1)
            {
                [self.stateVisitCounts removeObjectForKey:self.provisionalStateScope];
                [self.stateVisitOrder removeObject:self.provisionalStateScope];
            }
            else
            {
                self.stateVisitCounts[self.provisionalStateScope] = @(prevVisits - 1);
            }
        }
    }
    [self forgetLatestAction];
}

- (void)resetLearningWindow
{
    self.learningUpdatePending = NO;
    self.provisionalKey = nil;
    self.provisionalLastVisit = nil;
    [self.sarsaActions removeAllObjects];
    [self.sarsaRewards removeAllObjects];
    self.latestKey = nil;
}

- (void)blacklistActionID:(NSString *)actionID
{
    if(actionID.length > 0)
    {
        [self.blockedActionIDs removeObject:actionID];
        [self.blockedActionIDs addObject:actionID];
        while(self.blockedActionIDs.count > PGSelectorMaxBlockedActionIDs)
        {
            [self.blockedActionIDs removeObjectAtIndex:0];
        }
    }
}

- (void)clearBlockedActions
{
    [self.blockedActionIDs removeAllObjects];
}

- (void)decayActionValues:(double)factor
{
    for(PGActionMemory *memory in self.memory.allValues)
    {
        memory.value *= factor;
    }
}

- (NSArray<PGElementNode *> *)eligibleNodesIn:(NSArray<PGElementNode *> *)roots
{
    return [self eligibleNodesIn:roots discovery:NO];
}

- (NSArray<PGElementNode *> *)eligibleNodesIn:(NSArray<PGElementNode *> *)roots discovery:(BOOL)discovery
{
    NSMutableArray<PGElementNode *> *eligible = [NSMutableArray array];
    for(PGElementNode *root in roots)
    {
        [self collectEligible:root into:eligible discovery:discovery];
    }
    NSArray<PGElementNode *> *flat = [PGElementNode flattenedNodes:roots];
    NSMutableArray<PGElementNode *> *targets = [NSMutableArray array];
    for(PGElementNode *node in eligible)
    {
        // Only a unique, same-capture semantic control absorbs its own visual
        // child. The owner still has to pass every original eligibility check;
        // an excluded or banned owner cannot be bypassed via its decoration.
        // Missing/legacy/cross-generation/duplicate evidence retains old behavior.
        if(PGSelectorDecorationOwner(node, flat) != nil) continue;
        [targets addObject:node];
    }
    return targets;
}

- (void)collectEligible:(PGElementNode *)node into:(NSMutableArray<PGElementNode *> *)eligible discovery:(BOOL)discovery
{
    BOOL (^predicate)(PGElementNode *)=discovery && self.nodeDiscoveryEligibility!=nil ? self.nodeDiscoveryEligibility : self.nodeEligibility;
    BOOL sensitiveBlocked = (self.inputGenerator != nil && [[self primaryActForNode:node] isEqual:@"TYPE"] && [PGInputGenerator nodeIsSensitiveField:node]);
    if(!sensitiveBlocked && [PGActionFilter includeNode:node kind:PGActionFilterEnabled visits:0 target:self.target] &&
       (predicate == nil || predicate(node)))
    {
        [eligible addObject:node];
    }
    for(PGElementNode *child in node.children)
    {
        [self collectEligible:child into:eligible discovery:discovery];
    }
}

- (BOOL)nodeCanBeOperated:(PGElementNode *)node
{
    if(self.inputGenerator != nil && [[self primaryActForNode:node] isEqual:@"TYPE"] && [PGInputGenerator nodeIsSensitiveField:node])
    {
        return NO;
    }
    return [PGActionFilter includeNode:node kind:PGActionFilterEnabled visits:0];
}

- (PGElementNode *)chooseFrom:(NSArray<PGElementNode *> *)eligible
{
    NSString *stateScope = self.currentStateScope.length > 0 ? self.currentStateScope : (self.activity.length > 0 ? self.activity : @"_default");
    NSInteger currentStateVisits = self.stateVisitCounts[stateScope].integerValue + 1;
    self.stateVisitCounts[stateScope] = @(currentStateVisits);
    [self.stateVisitOrder removeObject:stateScope];
    [self.stateVisitOrder addObject:stateScope];
    while(self.stateVisitOrder.count > 1024)
    {
        NSString *oldest = self.stateVisitOrder.firstObject;
        [self.stateVisitOrder removeObjectAtIndex:0];
        if(oldest != nil) [self.stateVisitCounts removeObjectForKey:oldest];
    }
    self.provisionalStateScope = stateScope;

    PGAgentKind kind = self.kind == PGAgentKindUnspecified ? PGAgentKindNStepQ : self.kind;
    if(kind == PGAgentKindSataRL && [self shouldExplore])
    {
        return eligible[[self nextRandomUniform:(uint32_t)eligible.count]];
    }
    NSArray<PGElementNode *> *unvisited = [self unvisitedIn:eligible];
    NSArray<PGElementNode *> *fresh = [self nodes:unvisited knownToReuse:NO];
    if(fresh.count > 0)
    {
        return [self weightedNode:fresh];
    }
    NSArray<PGElementNode *> *promising = [self promisingReuseNodes:unvisited];
    if(promising.count > 0)
    {
        return [self nodeWithHighestScore:promising score:^double(PGElementNode *node) {
            double chance = [self.reuseModel fractionOfUnseenActivitiesForAction:[self keyForNode:node] seen:self.seenActivities];
            return 10.0 * chance + [self nextGumbelNoise];
        }];
    }
    if(unvisited.count > 0)
    {
        return unvisited[[self nextRandomUniform:(uint32_t)unvisited.count]];
    }
    if(self.stallExploration > 0 && (double)[self nextRandomUniform:1000] / 1000.0 < self.stallExploration)
    {
        return eligible[[self nextRandomUniform:(uint32_t)eligible.count]];
    }
    double ucbWeight = self.ucbExplorationWeight;
    double logVisits = log((double)MAX(currentStateVisits, 1) + 1.0);
    return [self nodeWithHighestScore:eligible score:^double(PGElementNode *node) {
        NSString *key = [self keyForNode:node];
        PGActionMemory *memory = self.memory[key];
        double value = memory.value;
        if(memory.visits < 1 && [self.reuseModel containsAction:key])
        {
            value += [self.reuseModel fractionOfUnseenActivitiesForAction:key seen:self.seenActivities];
        }
        double ucb = ucbWeight > 0 ? ucbWeight * sqrt(logVisits / ((double)memory.visits + 1.0)) : 0.0;
        return (value / 0.1) + ucb + [self nextGumbelNoise];
    }];
}

- (NSArray<PGElementNode *> *)nodes:(NSArray<PGElementNode *> *)nodes knownToReuse:(BOOL)known
{
    NSMutableArray<PGElementNode *> *matched = [NSMutableArray array];
    for(PGElementNode *node in nodes)
    {
        BOOL contains = [self.reuseModel containsAction:[self keyForNode:node]];
        if(contains == known)
        {
            [matched addObject:node];
        }
    }
    return matched;
}

- (NSArray<PGElementNode *> *)promisingReuseNodes:(NSArray<PGElementNode *> *)nodes
{
    NSMutableArray<PGElementNode *> *matched = [NSMutableArray array];
    for(PGElementNode *node in nodes)
    {
        NSString *key = [self keyForNode:node];
        if(![self.reuseModel containsAction:key])
        {
            continue;
        }
        if([self.reuseModel fractionOfUnseenActivitiesForAction:key seen:self.seenActivities] > 0.0001)
        {
            [matched addObject:node];
        }
    }
    return matched;
}

- (PGElementNode *)weightedNode:(NSArray<PGElementNode *> *)nodes
{
    NSInteger total = 0;
    for(PGElementNode *node in nodes)
    {
        total += MAX([PGActionFilter priorityForNode:node], 1);
    }
    if(total <= 0)
    {
        return nodes.firstObject;
    }
    NSInteger ticket = (NSInteger)[self nextRandomUniform:(uint32_t)total];
    NSInteger cursor = 0;
    for(PGElementNode *node in nodes)
    {
        cursor += MAX([PGActionFilter priorityForNode:node], 1);
        if(ticket < cursor)
        {
            return node;
        }
    }
    return nodes.lastObject;
}

- (PGElementNode *)nodeWithHighestScore:(NSArray<PGElementNode *> *)nodes
                                  score:(double (^)(PGElementNode *node))score
{
    if(nodes.count == 0) return nil;
    PGElementNode *best = nodes.firstObject;
    double bestScore = score(best);
    for(NSUInteger idx = 1; idx < nodes.count; idx++)
    {
        PGElementNode *node = nodes[idx];
        double value = score(node);
        if(value > bestScore)
        {
            best = node;
            bestScore = value;
        }
    }
    return best;
}

- (BOOL)shouldExplore
{
    double unit = (double)([self nextRandomUniform:100]) / 100.0;
    return unit < self.epsilon;
}

- (NSArray<PGElementNode *> *)unvisitedIn:(NSArray<PGElementNode *> *)nodes
{
    NSMutableArray<PGElementNode *> *unvisited = [NSMutableArray array];
    for(PGElementNode *node in nodes)
    {
        if(self.memory[[self keyForNode:node]].visits < 1)
        {
            [unvisited addObject:node];
        }
    }
    return unvisited;
}

- (void)absorbReward:(double)reward
{
    [self noteReward:reward];
    [self updateSarsaBootstrappingKey:nil];
}

- (void)noteReward:(double)reward
{
    self.provisionalKey = nil;
    self.provisionalLastVisit = nil;
    if(self.latestKey.length == 0 || self.sarsaActions.count <= self.sarsaRewards.count)
    {
        return;
    }
    [self.sarsaRewards addObject:@(reward)];
    self.learningUpdatePending = YES;
}

- (void)updateSarsaBootstrappingKey:(NSString *)newKey
{
    if(!self.learningUpdatePending) return;
    self.learningUpdatePending = NO;
    NSInteger count = MIN(self.sarsaActions.count, self.sarsaRewards.count);
    if(count == 0)
    {
        return;
    }
    double value = newKey.length > 0 ? self.memory[newKey].value : 0;
    for(NSInteger index = count - 1; index >= 0; index--)
    {
        value = self.sarsaRewards[index].doubleValue + self.discount * value;
        if(index == 0)
        {
            PGActionMemory *memory = self.memory[self.sarsaActions[index]];
            if(memory != nil)
            {
                double rate = self.learningRate > 0 ? self.learningRate : [PGExploreStrategy learningRateForObservations:self.graphObservations];
                memory.value += rate * (value - memory.value);
            }
        }
    }
}

- (double)reuseRewardForNodes:(NSArray<PGElementNode *> *)nodes stateVisits:(NSInteger)stateVisits
{
    if(self.latestKey.length == 0)
    {
        return 0;
    }
    double base = 1;
    if([self.reuseModel containsAction:self.latestKey])
    {
        base = [self.reuseModel fractionOfUnseenActivitiesForAction:self.latestKey seen:self.seenActivities];
    }
    base /= sqrt((double)[self memoryFor:self.latestKey].visits + 1.0);
    double expectation = 0;
    for(PGElementNode *node in [self eligibleNodesIn:nodes])
    {
        NSString *key = [self keyForNode:node];
        if(![self.reuseModel containsAction:key])
        {
            expectation += 1;
        }
        else if(self.memory[key].visits >= 1)
        {
            expectation += 0.5;
        }
        expectation += [self.reuseModel fractionOfUnseenActivitiesForAction:key seen:self.seenActivities];
    }
    NSInteger observed = stateVisits < 0 ? 0 : stateVisits;
    return base + expectation / sqrt((double)observed + 1.0);
}

- (void)rememberChoice:(NSString *)key
{
    PGActionMemory *chosen = [self memoryFor:key];
    self.provisionalKey = key;
    self.provisionalLastVisit = chosen.lastVisit;
    self.storedStepCount += 1;
    chosen.visits += 1;
    chosen.lastVisit = [NSDate date];
    self.latestKey = key;
    [self.sarsaActions addObject:key ?: @""];
    while(self.sarsaActions.count > PGSarsaWindow)
    {
        [self.sarsaActions removeObjectAtIndex:0];
        if(self.sarsaRewards.count > 0)
        {
            [self.sarsaRewards removeObjectAtIndex:0];
        }
    }
}

- (NSString *)keyForNode:(PGElementNode *)node
{
    return [self keyForNode:node activity:self.activity];
}

- (NSString *)keyForNode:(PGElementNode *)node activity:(NSString *)activity
{
    NSString *shared=self.nodeActionIdentity != nil ? self.nodeActionIdentity(node) : nil;
    if(shared.length) return shared;
    return [NSString stringWithFormat:@"%@|%@", activity ?: @"", PGNodeKey(node)];
}

- (PGActionMemory *)memoryFor:(NSString *)key
{
    if(key.length == 0)
    {
        key = @"";
    }
    PGActionMemory *memory = self.memory[key];
    if(memory == nil)
    {
        memory = [[PGActionMemory alloc] init];
        self.memory[key] = memory;
    }
    else
    {
        [self.memoryOrder removeObject:key];
    }
    [self.memoryOrder addObject:key];
    while(self.memory.count > PGSelectorMaxMemoryEntries && self.memoryOrder.count > 0)
    {
        NSString *evicted = self.memoryOrder.firstObject;
        [self.memoryOrder removeObjectAtIndex:0];
        [self.memory removeObjectForKey:evicted];
    }
    return memory;
}

- (NSString *)stateIDFor:(NSArray<PGElementNode *> *)roots activity:(NSString *)activity
{
    uint64_t hash = 1469598103934665603ULL;
    hash ^= (uint64_t)(activity ?: @"").hash;
    hash *= 1099511628211ULL;
    for(PGElementNode *root in roots)
    {
        hash ^= [root structureHashMixingIndex:YES];
        hash *= 1099511628211ULL;
    }
    return [NSString stringWithFormat:@"%llx", hash];
}

@end
