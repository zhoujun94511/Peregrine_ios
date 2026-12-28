#import "PGNavigationCycleGuard.h"

static const NSUInteger PGNavigationWindowLimit = 64;
static const NSUInteger PGNavigationMaxPeriod = 8;
static const NSUInteger PGNavigationPeriodicRepeats = 3;
static const NSUInteger PGNavigationIntermittentLimit = 4;
static const NSUInteger PGNavigationMaxKnownStates = 2048;
static const NSUInteger PGNavigationMaxBlockedEdges = 2048;
static const NSUInteger PGNavigationBlockTTLSteps = 40;

static NSString *PGNavigationStripDigits(NSString *text)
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

static uint64_t PGNavigationHash(NSString *text)
{
    NSData *utf8 = [text dataUsingEncoding:NSUTF8StringEncoding];
    const uint8_t *bytes = utf8.bytes;
    uint64_t h = 14695981039346656037ULL;
    for(NSUInteger i = 0; i < utf8.length; i++)
    {
        h ^= (uint64_t)bytes[i];
        h *= 1099511628211ULL;
    }
    return h;
}

@interface PGNavigationTransition : NSObject
@property (nonatomic, copy) NSString *fromLoop;
@property (nonatomic, copy) NSString *toLoop;
@property (nonatomic, copy) NSString *physicalEdge;
@property (nonatomic, copy) NSString *semanticEdge;
@end
@implementation PGNavigationTransition
@end

@implementation PGNavigationCycleVerdict
@end

@implementation PGNavigationCycleGuard
{
    NSMutableOrderedSet<NSString *> *_knownLoopStates;
    NSMutableArray<PGNavigationTransition *> *_window;
    NSMutableOrderedSet<NSString *> *_blockedPhysicalEdges;
    NSMutableOrderedSet<NSString *> *_blockedSemanticEdges;
    NSMutableDictionary<NSString *, NSNumber *> *_physicalExpiry;
    NSMutableDictionary<NSString *, NSNumber *> *_semanticExpiry;
    NSUInteger _stepCounter;
    NSUInteger _cycleDetections;
    NSDictionary *_lastCycle;
}

- (instancetype)init
{
    self = [super init];
    if(self != nil)
    {
        _knownLoopStates = [NSMutableOrderedSet orderedSet];
        _window = [NSMutableArray array];
        _blockedPhysicalEdges = [NSMutableOrderedSet orderedSet];
        _blockedSemanticEdges = [NSMutableOrderedSet orderedSet];
        _physicalExpiry = [NSMutableDictionary dictionary];
        _semanticExpiry = [NSMutableDictionary dictionary];
    }
    return self;
}

- (void)pruneExpiredBlocks
{
    if(_blockedPhysicalEdges.count > 0)
    {
        NSMutableArray<NSString *> *expired = nil;
        for(NSString *edge in _blockedPhysicalEdges)
        {
            NSNumber *until = _physicalExpiry[edge];
            if(until != nil && _stepCounter >= until.unsignedIntegerValue)
            {
                if(expired == nil) expired = [NSMutableArray array];
                [expired addObject:edge];
            }
        }
        for(NSString *edge in expired)
        {
            [_blockedPhysicalEdges removeObject:edge];
            [_physicalExpiry removeObjectForKey:edge];
        }
    }
    if(_blockedSemanticEdges.count > 0)
    {
        NSMutableArray<NSString *> *expired = nil;
        for(NSString *edge in _blockedSemanticEdges)
        {
            NSNumber *until = _semanticExpiry[edge];
            if(until != nil && _stepCounter >= until.unsignedIntegerValue)
            {
                if(expired == nil) expired = [NSMutableArray array];
                [expired addObject:edge];
            }
        }
        for(NSString *edge in expired)
        {
            [_blockedSemanticEdges removeObject:edge];
            [_semanticExpiry removeObjectForKey:edge];
        }
    }
}

- (NSUInteger)cycleDetections { return _cycleDetections; }
- (NSUInteger)blockedEdgeCount
{
    [self pruneExpiredBlocks];
    return _blockedPhysicalEdges.count + _blockedSemanticEdges.count;
}
- (NSSet<NSString *> *)blockedPhysicalEdges
{
    [self pruneExpiredBlocks];
    return [_blockedPhysicalEdges.set copy];
}
- (NSSet<NSString *> *)blockedSemanticEdges
{
    [self pruneExpiredBlocks];
    return [_blockedSemanticEdges.set copy];
}
- (NSDictionary *)lastCycle { return [_lastCycle copy]; }

- (void)rememberLoopState:(NSString *)loopKey
{
    if(loopKey.length == 0) return;
    [_knownLoopStates removeObject:loopKey];
    [_knownLoopStates addObject:loopKey];
    while(_knownLoopStates.count > PGNavigationMaxKnownStates)
    {
        [_knownLoopStates removeObjectAtIndex:0];
    }
}

- (void)addBlockedPhysicalEdges:(NSSet<NSString *> *)edges
{
    NSNumber *expiry = @(_stepCounter + PGNavigationBlockTTLSteps);
    for(NSString *edge in edges)
    {
        [_blockedPhysicalEdges removeObject:edge];
        [_blockedPhysicalEdges addObject:edge];
        _physicalExpiry[edge] = expiry;
    }
    while(_blockedPhysicalEdges.count > PGNavigationMaxBlockedEdges)
    {
        NSString *oldest = _blockedPhysicalEdges.firstObject;
        [_blockedPhysicalEdges removeObjectAtIndex:0];
        if(oldest != nil) [_physicalExpiry removeObjectForKey:oldest];
    }
}

- (void)addBlockedSemanticEdges:(NSSet<NSString *> *)edges
{
    NSNumber *expiry = @(_stepCounter + PGNavigationBlockTTLSteps);
    for(NSString *edge in edges)
    {
        [_blockedSemanticEdges removeObject:edge];
        [_blockedSemanticEdges addObject:edge];
        _semanticExpiry[edge] = expiry;
    }
    while(_blockedSemanticEdges.count > PGNavigationMaxBlockedEdges)
    {
        NSString *oldest = _blockedSemanticEdges.firstObject;
        [_blockedSemanticEdges removeObjectAtIndex:0];
        if(oldest != nil) [_semanticExpiry removeObjectForKey:oldest];
    }
}

+ (NSString *)navigationLoopKeyForNodes:(NSArray<PGElementNode *> *)nodes
                               activity:(NSString *)activity
{
    NSString *act = [[activity ?: @"" stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] lowercaseString];
    NSMutableSet<NSString *> *tokens = [NSMutableSet set];
    for(PGElementNode *node in [PGElementNode flattenedNodes:nodes ?: @[]])
    {
        if(!node.visible || node.rect.width <= 0 || node.rect.height <= 0) continue;
        if(!(node.clickable || node.interactive || node.scrollable)) continue;
        NSString *type = (node.type ?: @"").lowercaseString;
        NSString *ident = PGNavigationStripDigits(node.identifier ?: @"");
        NSString *label = PGNavigationStripDigits(node.label ?: @"");
        if(ident.length == 0 && label.length == 0)
        {
            [tokens addObject:type];
        }
        else
        {
            [tokens addObject:[NSString stringWithFormat:@"%@:%@:%@", type, ident, label]];
        }
    }
    NSArray<NSString *> *sorted = [[tokens allObjects] sortedArrayUsingSelector:@selector(compare:)];
    if(sorted.count > 48) sorted = [sorted subarrayWithRange:NSMakeRange(0, 48)];
    NSString *joined = [NSString stringWithFormat:@"%@|%@", act, [sorted componentsJoinedByString:@";"]];
    return [NSString stringWithFormat:@"nav:%016llx", (unsigned long long)PGNavigationHash(joined)];
}

+ (NSString *)semanticEdgeKeyFromLoop:(NSString *)fromLoop
                               toLoop:(NSString *)toLoop
                            actionTag:(NSString *)actionTag
{
    return [NSString stringWithFormat:@"%@->%@|%@",
            fromLoop ?: @"", toLoop ?: @"", PGNavigationStripDigits(actionTag ?: @"")];
}

- (void)tickStep
{
    _stepCounter += 1;
    [self pruneExpiredBlocks];
}

- (PGNavigationCycleVerdict *)recordTransitionFromLoop:(NSString *)fromLoop
                                                toLoop:(NSString *)toLoop
                                          physicalEdge:(NSString *)physicalEdge
                                          semanticEdge:(NSString *)semanticEdge
{
    PGNavigationCycleVerdict *verdict = [[PGNavigationCycleVerdict alloc] init];
    verdict.reason = @"";
    verdict.blockedPhysicalEdges = [NSSet set];
    verdict.blockedSemanticEdges = [NSSet set];
    if(fromLoop.length == 0 || toLoop.length == 0) return verdict;
    _stepCounter += 1;
    [self pruneExpiredBlocks];

    if(![_knownLoopStates containsObject:fromLoop])
    {
        [self rememberLoopState:fromLoop];
    }
    if(![_knownLoopStates containsObject:toLoop])
    {
        // Progress resets suspicion window so normal forward discovery never trips.
        [self rememberLoopState:toLoop];
        [_window removeAllObjects];
        return verdict;
    }

    PGNavigationTransition *entry = [[PGNavigationTransition alloc] init];
    entry.fromLoop = fromLoop;
    entry.toLoop = toLoop;
    entry.physicalEdge = physicalEdge ?: @"";
    entry.semanticEdge = semanticEdge.length > 0 ? semanticEdge : [NSString stringWithFormat:@"%@->%@", fromLoop, toLoop];
    [_window addObject:entry];
    while(_window.count > PGNavigationWindowLimit)
    {
        [_window removeObjectAtIndex:0];
    }

    // 1. Check periodic cycles of length 1..8 repeated 3 consecutive times.
    NSUInteger count = _window.count;
    for(NSUInteger period = 1; period <= PGNavigationMaxPeriod; period++)
    {
        NSUInteger needed = period * PGNavigationPeriodicRepeats;
        if(count < needed) break;
        BOOL matched = YES;
        NSUInteger baseStart = count - period;
        for(NSUInteger r = 1; r < PGNavigationPeriodicRepeats && matched; r++)
        {
            NSUInteger cmpStart = count - (r + 1) * period;
            for(NSUInteger offset = 0; offset < period; offset++)
            {
                PGNavigationTransition *a = _window[baseStart + offset];
                PGNavigationTransition *b = _window[cmpStart + offset];
                if(![a.fromLoop isEqual:b.fromLoop] || ![a.toLoop isEqual:b.toLoop])
                {
                    matched = NO;
                    break;
                }
            }
        }
        if(matched)
        {
            NSMutableSet<NSString *> *phys = [NSMutableSet set];
            NSMutableSet<NSString *> *sem = [NSMutableSet set];
            for(NSUInteger i = count - needed; i < count; i++)
            {
                PGNavigationTransition *t = _window[i];
                if(t.physicalEdge.length > 0) [phys addObject:t.physicalEdge];
                if(t.semanticEdge.length > 0) [sem addObject:t.semanticEdge];
            }
            [self addBlockedPhysicalEdges:phys];
            [self addBlockedSemanticEdges:sem];
            _cycleDetections += 1;
            verdict.detected = YES;
            verdict.reason = @"periodic_cycle";
            verdict.period = period;
            verdict.repetitions = PGNavigationPeriodicRepeats;
            verdict.blockedPhysicalEdges = phys;
            verdict.blockedSemanticEdges = sem;
            _lastCycle = @{
                @"reason": verdict.reason,
                @"period": @(period),
                @"repetitions": @(PGNavigationPeriodicRepeats),
                @"blocked_physical": @(phys.count),
                @"blocked_semantic": @(sem.count)
            };
            [_window removeAllObjects];
            return verdict;
        }
    }

    // 2. Check interrupted intermittent repetition within the same progress window.
    NSUInteger repeats = 0;
    NSMutableSet<NSString *> *phys = [NSMutableSet set];
    NSMutableSet<NSString *> *sem = [NSMutableSet set];
    for(PGNavigationTransition *t in _window)
    {
        if([t.fromLoop isEqual:fromLoop] && [t.toLoop isEqual:toLoop])
        {
            repeats += 1;
            if(t.physicalEdge.length > 0) [phys addObject:t.physicalEdge];
            if(t.semanticEdge.length > 0) [sem addObject:t.semanticEdge];
        }
    }
    if(repeats >= PGNavigationIntermittentLimit)
    {
        [self addBlockedPhysicalEdges:phys];
        [self addBlockedSemanticEdges:sem];
        _cycleDetections += 1;
        verdict.detected = YES;
        verdict.reason = @"intermittent_cycle";
        verdict.period = 1;
        verdict.repetitions = repeats;
        verdict.blockedPhysicalEdges = phys;
        verdict.blockedSemanticEdges = sem;
        _lastCycle = @{
            @"reason": verdict.reason,
            @"period": @1,
            @"repetitions": @(repeats),
            @"blocked_physical": @(phys.count),
            @"blocked_semantic": @(sem.count)
        };
        [_window removeAllObjects];
        return verdict;
    }

    return verdict;
}

- (BOOL)isPhysicalEdgeBlocked:(NSString *)physicalEdge semanticEdge:(NSString *)semanticEdge
{
    [self pruneExpiredBlocks];
    if(physicalEdge.length > 0 && [_blockedPhysicalEdges containsObject:physicalEdge]) return YES;
    if(semanticEdge.length > 0 && [_blockedSemanticEdges containsObject:semanticEdge]) return YES;
    return NO;
}

- (void)decayBlocksOnRestart
{
    [self pruneExpiredBlocks];
    for(NSString *edge in [_blockedPhysicalEdges.array copy])
    {
        NSUInteger until = _physicalExpiry[edge].unsignedIntegerValue;
        NSUInteger remaining = until > _stepCounter ? (until - _stepCounter) : 0;
        if(remaining <= 1)
        {
            [_blockedPhysicalEdges removeObject:edge];
            [_physicalExpiry removeObjectForKey:edge];
        }
        else
        {
            _physicalExpiry[edge] = @(_stepCounter + remaining / 2);
        }
    }
    for(NSString *edge in [_blockedSemanticEdges.array copy])
    {
        NSUInteger until = _semanticExpiry[edge].unsignedIntegerValue;
        NSUInteger remaining = until > _stepCounter ? (until - _stepCounter) : 0;
        if(remaining <= 1)
        {
            [_blockedSemanticEdges removeObject:edge];
            [_semanticExpiry removeObjectForKey:edge];
        }
        else
        {
            _semanticExpiry[edge] = @(_stepCounter + remaining / 2);
        }
    }
}

- (void)reset
{
    [_knownLoopStates removeAllObjects];
    [_window removeAllObjects];
    [_blockedPhysicalEdges removeAllObjects];
    [_blockedSemanticEdges removeAllObjects];
    [_physicalExpiry removeAllObjects];
    [_semanticExpiry removeAllObjects];
    _stepCounter = 0;
    _cycleDetections = 0;
    _lastCycle = nil;
}

@end
