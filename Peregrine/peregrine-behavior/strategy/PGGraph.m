#import "PGGraph.h"
#import "PGRouteAction.h"
#include <math.h>

@implementation PGState
@end

@interface PGTransition ()
@property (nonatomic, assign) double routeBaseMilliseconds;
@property (nonatomic, assign, readwrite) NSUInteger routeCostSamples;
@property (nonatomic, assign, readwrite) NSUInteger confirmedArrivals;
@property (nonatomic, assign, readwrite) NSUInteger failedArrivals;
@end

@implementation PGTransition
@synthesize routeAction=_routeAction;
- (double)routeCostMilliseconds
{
    double base=self.routeCostSamples ? self.routeBaseMilliseconds : 1000;
    return base*(1+(double)self.failedArrivals/(self.confirmedArrivals+1));
}
- (void)setRouteAction:(PGRouteAction *)action
{
    BOOL same=_routeAction==action || (_routeAction!=nil && action!=nil &&
        [_routeAction.act isEqual:action.act] &&
        (_routeAction.text==action.text || [_routeAction.text isEqual:action.text]));
    if(!same)
    {self.routeCostSamples=0;self.routeBaseMilliseconds=0;self.confirmedArrivals=0;self.failedArrivals=0;}
    _routeAction=action;
}
@end

static const NSUInteger PGGraphRouteStateLimit = 1024;
static const NSUInteger PGGraphRouteEdgeLimit = 8192;
static const NSUInteger PGGraphMaxStates = 2048;
static const NSUInteger PGGraphMaxEdges = 16384;

static NSString *PGEdgeKey(PGState *from, NSString *actionID, PGState *to)
{
    return [NSString stringWithFormat:@"%@\n%@\n%@", from.key ?: @"", actionID ?: @"", to.key ?: @""];
}

@interface PGGraph ()
@property (nonatomic, strong) NSMutableDictionary<NSString *, PGState *> *stateByKey;
@property (nonatomic, strong) NSMutableOrderedSet<NSString *> *stateOrder;
@property (nonatomic, strong) NSMutableOrderedSet<PGTransition *> *edgeOrder;
@property (nonatomic, strong) NSMutableDictionary<NSString *, PGTransition *> *edgeByKey;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSMutableArray<PGTransition *> *> *edgesFrom;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSSet<NSString *> *> *availableActionIDsByState;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSMutableSet<NSString *> *> *attemptedActionIDsByState;
@property (nonatomic, assign, readwrite) NSInteger observationCount;
@end

@implementation PGGraph

- (instancetype)init
{
    self = [super init];
    if(self != nil)
    {
        _stateByKey = [NSMutableDictionary dictionary];
        _stateOrder = [NSMutableOrderedSet orderedSet];
        _edgeOrder = [NSMutableOrderedSet orderedSet];
        _edgeByKey = [NSMutableDictionary dictionary];
        _edgesFrom = [NSMutableDictionary dictionary];
        _availableActionIDsByState = [NSMutableDictionary dictionary];
        _attemptedActionIDsByState = [NSMutableDictionary dictionary];
    }
    return self;
}

- (NSArray<PGState *> *)states
{
    return self.stateByKey.allValues;
}

- (NSArray<PGTransition *> *)transitions
{
    return self.edgeOrder.array;
}

- (PGState *)stateForNodes:(NSArray<PGElementNode *> *)nodes
                  activity:(NSString *)activity
                   created:(BOOL *)created
{
    uint64_t hash = 1469598103934665603ULL;
    hash ^= (uint64_t)(activity ?: @"").hash;
    hash *= 1099511628211ULL;
    for(PGElementNode *node in nodes)
    {
        hash ^= [node structureHashMixingIndex:YES];
        hash *= 1099511628211ULL;
    }
    NSString *key = [NSString stringWithFormat:@"%@:%llx", activity ?: @"", hash];
    return [self stateForKey:key activity:activity created:created];
}

- (void)evictOldestStateIfNeeded
{
    while(self.stateByKey.count > PGGraphMaxStates && self.stateOrder.count > 0)
    {
        NSString *evictedKey = self.stateOrder.firstObject;
        [self.stateOrder removeObjectAtIndex:0];
        [self.stateByKey removeObjectForKey:evictedKey];
        [self.availableActionIDsByState removeObjectForKey:evictedKey];
        [self.attemptedActionIDsByState removeObjectForKey:evictedKey];
        [self.edgesFrom removeObjectForKey:evictedKey];
        NSMutableArray<PGTransition *> *toRemove = [NSMutableArray array];
        for(PGTransition *edge in self.edgeOrder)
        {
            if([edge.from.key isEqualToString:evictedKey] || [edge.to.key isEqualToString:evictedKey])
            {
                [self.edgeByKey removeObjectForKey:PGEdgeKey(edge.from, edge.actionID, edge.to)];
                if(![edge.from.key isEqualToString:evictedKey])
                {
                    [self.edgesFrom[edge.from.key ?: @""] removeObjectIdenticalTo:edge];
                }
                [toRemove addObject:edge];
            }
        }
        for(PGTransition *edge in toRemove) [self.edgeOrder removeObject:edge];
    }
}

- (PGState *)stateForKey:(NSString *)key activity:(NSString *)activity created:(BOOL *)created
{
    PGState *state = self.stateByKey[key];
    if(created != NULL)
    {
        *created = state == nil;
    }
    if(state == nil)
    {
        state = [[PGState alloc] init];
        state.key = key;
        state.activity = activity ?: @"";
        self.stateByKey[key] = state;
    }
    else
    {
        [self.stateOrder removeObject:key];
    }
    if(key != nil)
    {
        [self.stateOrder addObject:key];
    }
    [self evictOldestStateIfNeeded];
    state.visits += 1;
    self.observationCount += 1;
    return state;
}

- (PGTransition *)transitionFrom:(PGState *)from actionID:(NSString *)actionID to:(PGState *)to
{
    return self.edgeByKey[PGEdgeKey(from, actionID, to)];
}

- (NSArray<PGTransition *> *)transitionsFromState:(PGState *)state
{
    if(state.key.length == 0) return @[];
    return self.edgesFrom[state.key] ?: @[];
}

- (PGTransition *)addTransitionFrom:(PGState *)from actionID:(NSString *)actionID to:(PGState *)to
{
    NSString *key = PGEdgeKey(from, actionID, to);
    PGTransition *existing = self.edgeByKey[key];
    if(existing != nil)
    {
        // O(1) LRU touch in NSMutableOrderedSet so active hub edges survive eviction.
        [self.edgeOrder removeObject:existing];
        [self.edgeOrder addObject:existing];
        return existing;
    }
    while(self.edgeOrder.count >= PGGraphMaxEdges)
    {
        PGTransition *oldest = self.edgeOrder.firstObject;
        [self.edgeOrder removeObjectAtIndex:0];
        [self.edgeByKey removeObjectForKey:PGEdgeKey(oldest.from, oldest.actionID, oldest.to)];
        [self.edgesFrom[oldest.from.key ?: @""] removeObjectIdenticalTo:oldest];
    }
    PGTransition *edge = [[PGTransition alloc] init];
    edge.from = from;
    edge.to = to;
    edge.actionID = actionID ?: @"";
    [self.edgeOrder addObject:edge];
    self.edgeByKey[key] = edge;
    NSString *fromKey = from.key ?: @"";
    NSMutableArray<PGTransition *> *outgoing = self.edgesFrom[fromKey];
    if(outgoing == nil)
    {
        outgoing = [NSMutableArray array];
        self.edgesFrom[fromKey] = outgoing;
    }
    [outgoing addObject:edge];
    return edge;
}

- (void)noteAvailableActionIDs:(NSSet<NSString *> *)actionIDs forState:(PGState *)state
{
    if(state.key == nil || self.stateByKey[state.key] == nil)
    {
        return;
    }
    NSMutableSet<NSString *> *available = [NSMutableSet set];
    for(NSString *actionID in actionIDs)
    {
        if(actionID.length > 0)
        {
            [available addObject:actionID];
        }
    }
    self.availableActionIDsByState[state.key] = [available copy];
}

- (void)noteAttemptedActionID:(NSString *)actionID inState:(PGState *)state
{
    if(actionID.length == 0 || state.key == nil || self.stateByKey[state.key] == nil)
    {
        return;
    }
    NSMutableSet<NSString *> *attempted = self.attemptedActionIDsByState[state.key];
    if(attempted == nil)
    {
        attempted = [NSMutableSet set];
        self.attemptedActionIDsByState[state.key] = attempted;
    }
    if(attempted.count < 4096 || [attempted containsObject:actionID])
    {
        [attempted addObject:actionID];
    }
}

- (NSSet<NSString *> *)unexploredActionIDsForState:(PGState *)state
{
    if(state.key == nil || self.stateByKey[state.key] == nil)
    {
        return [NSSet set];
    }
    NSMutableSet<NSString *> *unexplored = [self.availableActionIDsByState[state.key] mutableCopy];
    if(unexplored == nil)
    {
        return [NSSet set];
    }
    NSSet<NSString *> *attempted = self.attemptedActionIDsByState[state.key];
    if(attempted != nil)
    {
        [unexplored minusSet:attempted];
    }
    return [unexplored copy];
}

- (NSArray<PGTransition *> *)routeToUnexploredStateFrom:(PGState *)state
{
    return [self routeToUnexploredStateFrom:state avoidingActionIDs:nil];
}

- (void)noteTraversalForTransition:(PGTransition *)edge confirmed:(BOOL)confirmed elapsedMilliseconds:(double)elapsed
{
    if(edge==nil || self.edgeByKey[PGEdgeKey(edge.from,edge.actionID,edge.to)]!=edge) return;
    if(edge.confirmedArrivals+edge.failedArrivals>=64)
    {edge.confirmedArrivals/=2;edge.failedArrivals/=2;}
    if(confirmed) edge.confirmedArrivals++; else edge.failedArrivals++;
    if(isfinite(elapsed) && elapsed>0)
    {
        double sample=MAX(1000,MIN(60000,elapsed));
        // A quick exception is not a quick arrival. Failed observations may
        // increase cost, never pull the successful-arrival estimate downward.
        if(!confirmed) sample=MAX(sample,edge.routeCostSamples ? edge.routeBaseMilliseconds : 1000);
        edge.routeBaseMilliseconds=edge.routeCostSamples ? .75*edge.routeBaseMilliseconds+.25*sample : sample;
        edge.routeCostSamples=MIN(64,edge.routeCostSamples+1);
    }
}

- (NSArray<PGTransition *> *)routeToUnexploredStateFrom:(PGState *)state avoidingActionIDs:(NSSet<NSString *> *)avoiding
{
    return [self routeToUnexploredStateFrom:state avoidingActionIDs:avoiding availableFirstActionIDs:nil];
}

- (NSArray<PGTransition *> *)routeToUnexploredStateFrom:(PGState *)state avoidingActionIDs:(NSSet<NSString *> *)avoiding availableFirstActionIDs:(NSSet<NSString *> *)firstActions
{
    return [self routeToUnexploredStateFrom:state avoidingActionIDs:avoiding availableFirstActionIDs:firstActions deferringGoalStateKeys:nil];
}

- (NSArray<PGTransition *> *)routeToUnexploredStateFrom:(PGState *)state avoidingActionIDs:(NSSet<NSString *> *)avoiding availableFirstActionIDs:(NSSet<NSString *> *)firstActions deferringGoalStateKeys:(NSSet<NSString *> *)deferred
{
    return [self routeToUnexploredStateFrom:state avoidingActionIDs:avoiding availableFirstActionIDs:firstActions
        deferringGoalStateKeys:deferred seekingGoalStateKey:nil];
}

- (NSArray<PGTransition *> *)routeToUnexploredStateFrom:(PGState *)state avoidingActionIDs:(NSSet<NSString *> *)avoiding availableFirstActionIDs:(NSSet<NSString *> *)firstActions deferringGoalStateKeys:(NSSet<NSString *> *)deferred seekingGoalStateKey:(NSString *)goal
{
    return [self routeToUnexploredStateFrom:state avoidingActionIDs:avoiding availableFirstActionIDs:firstActions
        deferringGoalStateKeys:deferred seekingGoalStateKey:goal avoidingFirstTransitions:nil];
}

- (NSArray<PGTransition *> *)routeToUnexploredStateFrom:(PGState *)state avoidingActionIDs:(NSSet<NSString *> *)avoiding availableFirstActionIDs:(NSSet<NSString *> *)firstActions deferringGoalStateKeys:(NSSet<NSString *> *)deferred seekingGoalStateKey:(NSString *)goal avoidingFirstTransitions:(NSSet<PGTransition *> *)firstTransitions
{
    NSString *startKey = state.key;
    if(startKey == nil || self.stateByKey[startKey] == nil)
    {
        return nil;
    }
    NSMutableArray<NSString *> *queue = [NSMutableArray arrayWithObject:startKey];
    NSMutableDictionary<NSString *,NSNumber *> *costs=[@{startKey:@0} mutableCopy];
    NSMutableSet<NSString *> *settled=[NSMutableSet new];
    NSMutableDictionary<NSString *, PGTransition *> *predecessors = [NSMutableDictionary dictionary];
    NSUInteger budget = MIN(PGGraphRouteStateLimit, self.stateByKey.count);
    NSUInteger examinedEdges = 0;
    for(NSUInteger index = 0; queue.count && index < budget; index++)
    {
        NSUInteger minimum=0;
        for(NSUInteger i=1;i<queue.count;i++)
            if([costs[queue[i]] doubleValue]<[costs[queue[minimum]] doubleValue]) minimum=i;
        NSString *key=queue[minimum];[queue removeObjectAtIndex:minimum];[settled addObject:key];
        NSMutableSet *frontier=[[self unexploredActionIDsForState:self.stateByKey[key]] mutableCopy];
        if([key isEqual:startKey] && firstActions!=nil) [frontier intersectSet:firstActions];
        if(frontier.count > 0 && ![deferred containsObject:key] && (goal==nil || [goal isEqual:key]))
        {
            NSMutableArray<PGTransition *> *reverseRoute = [NSMutableArray array];
            for(NSUInteger hops = 0; hops < budget; hops++)
            {
                if([key isEqualToString:startKey])
                {
                    return reverseRoute.reverseObjectEnumerator.allObjects;
                }
                PGTransition *edge = predecessors[key];
                if(edge == nil)
                {
                    return nil;
                }
                [reverseRoute addObject:edge];
                key = edge.from.key;
            }
            return nil;
        }
        // A state budget prevents new admissions, not relaxation between
        // already admitted states or checking their remaining frontier.
        if(examinedEdges >= PGGraphRouteEdgeLimit)
        {
            continue;
        }
        NSSet<NSString *> *available = self.availableActionIDsByState[key];
        for(PGTransition *edge in self.edgesFrom[key])
        {
            if(examinedEdges >= PGGraphRouteEdgeLimit)
            {
                break;
            }
            examinedEdges += 1;
            NSString *nextKey = edge.to.key;
            NSString *scopedAction = nil;
            NSString *predictedKey = nil;
            if(avoiding.count > 0)
            {
                scopedAction = [NSString stringWithFormat:@"%@@%@", key, edge.actionID];
                predictedKey = [NSString stringWithFormat:@"%@|%@|%@", key, edge.actionID, nextKey ?: @""];
            }
            if(edge.actionID.length == 0 || nextKey == nil ||
               (edge.routeAction != nil && !edge.routeAction.replayable) ||
               self.stateByKey[nextKey] == nil || [settled containsObject:nextKey] ||
               [avoiding containsObject:edge.actionID] ||
               (scopedAction != nil && [avoiding containsObject:scopedAction]) ||
               (predictedKey != nil && [avoiding containsObject:predictedKey]) ||
               ([key isEqual:startKey] && [firstTransitions containsObject:edge]) ||
               (available != nil && ![available containsObject:edge.actionID]) ||
               ([key isEqual:startKey] && firstActions!=nil && ![firstActions containsObject:edge.actionID]))
            {
                continue;
            }
            BOOL admitted=costs[nextKey]!=nil;
            if(!admitted && costs.count>=budget) continue;
            double candidate=[costs[key] doubleValue]+edge.routeCostMilliseconds;
            if(admitted && candidate>=[costs[nextKey] doubleValue]) continue;
            costs[nextKey]=@(candidate);
            predecessors[nextKey] = edge;
            if(!admitted) [queue addObject:nextKey];
        }
    }
    return nil;
}

- (NSSet<NSString *> *)actionIDsTouchingStateKeys:(NSSet<NSString *> *)keys
{
    NSMutableSet<NSString *> *actions = [NSMutableSet set];
    for(NSString *fromKey in keys)
    {
        for(PGTransition *edge in self.edgesFrom[fromKey])
        {
            if(edge.actionID.length > 0 && [keys containsObject:edge.to.key])
            {
                [actions addObject:edge.actionID];
            }
        }
    }
    return actions;
}

@end
