#import "PGInputReadiness.h"
#import "PGElementQuery.h"
#import "PGSnapshotTree.h"
#import "PGInjectionGuard.h"
#import "PGActionTiming.h"
#import "PGEventLog.h"

static BOOL PGInputType(NSString *type)
{
    NSString *name = type.lowercaseString;
    return [name containsString:@"textfield"] || [name containsString:@"textview"] || [name containsString:@"searchfield"];
}

// Preserve multiplicity, geometry and protection-relevant attributes. Even an
// unchanged label can become a protected preview when its image is enlarged.
// Keyboard-induced layout changes conservatively cancel this fallback. A
// rejected fresh tree is diagnostic only, never an exploration input.
static NSDictionary *PGInputPage(NSArray<PGElementNode *> *nodes)
{
    NSArray *flat = [PGElementNode flattenedNodes:nodes];
    if(flat.count == 0 || flat.count > 2048) return nil;
    NSMutableDictionary *counts = [NSMutableDictionary dictionaryWithCapacity:flat.count];
    for(PGElementNode *node in flat)
    {
        NSString *type = node.type ?: @"";
        NSString *ident = node.identifier ?: @"";
        NSString *label = node.label ?: @"";
        NSString *val = PGInputType(node.type) ? @"" : (node.value ?: @"");
        int enabledTag = node.enabled == nil ? -1 : (node.enabled.boolValue ? 1 : 0);
        NSString *key = [NSString stringWithFormat:@"%lu:%@|%lu:%@|%lu:%@|%lu:%@|%d|%ld,%ld,%ld,%ld|%d%d%d%d%d",
            (unsigned long)type.length, type, (unsigned long)ident.length, ident,
            (unsigned long)label.length, label, (unsigned long)val.length, val,
            enabledTag, (long)node.rect.left, (long)node.rect.top, (long)node.rect.width, (long)node.rect.height,
            node.visible ? 1 : 0, node.clickable ? 1 : 0, node.interactive ? 1 : 0, node.scrollable ? 1 : 0, node.sheet ? 1 : 0];
        counts[key] = @([counts[key] unsignedIntegerValue] + 1);
    }
    return [counts copy];
}

static NSString *PGInputInvariantKey(PGElementNode *node)
{
    NSString *type = node.type ?: @"";
    NSString *ident = node.identifier ?: @"";
    NSString *label = node.label ?: @"";
    NSString *val = PGInputType(node.type) ? @"" : (node.value ?: @"");
    int enabledTag = node.enabled == nil ? -1 : (node.enabled.boolValue ? 1 : 0);
    return [NSString stringWithFormat:@"%lu:%@|%lu:%@|%lu:%@|%lu:%@|%d|%ld,%ld,%ld|%d%d%d%d%d",
        (unsigned long)type.length, type, (unsigned long)ident.length, ident,
        (unsigned long)label.length, label, (unsigned long)val.length, val,
        enabledTag, (long)node.rect.left, (long)node.rect.width, (long)node.rect.height,
        node.visible ? 1 : 0, node.clickable ? 1 : 0, node.interactive ? 1 : 0, node.scrollable ? 1 : 0, node.sheet ? 1 : 0];
}

// Keyboard avoidance commonly shifts the focused field and its sibling form
// rows upward without changing any control's identity, size, or semantics.
// Accept only an exact 1-to-1 invariant set with uniform non-positive Y shift.
static BOOL PGInputPageShiftedOnlyForKeyboard(NSArray<PGElementNode *> *beforeNodes,
                                              NSArray<PGElementNode *> *afterNodes,
                                              PGElementNode *source)
{
    NSArray<PGElementNode *> *before = [PGElementNode flattenedNodes:beforeNodes];
    NSArray<PGElementNode *> *after = [PGElementNode flattenedNodes:afterNodes];
    if(before.count == 0 || before.count > 2048 || before.count != after.count || source == nil) return NO;
    NSMutableDictionary<NSString *, NSMutableArray<NSNumber *> *> *beforeTops = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSMutableArray<NSNumber *> *> *afterTops = [NSMutableDictionary dictionary];
    for(PGElementNode *node in before)
    {
        NSString *key = PGInputInvariantKey(node);
        if(key == nil) return NO;
        if(beforeTops[key] == nil) beforeTops[key] = [NSMutableArray array];
        [beforeTops[key] addObject:@(node.rect.top)];
    }
    for(PGElementNode *node in after)
    {
        NSString *key = PGInputInvariantKey(node);
        if(key == nil) return NO;
        if(afterTops[key] == nil) afterTops[key] = [NSMutableArray array];
        [afterTops[key] addObject:@(node.rect.top)];
    }
    if(beforeTops.count != afterTops.count) return NO;
    NSString *sourceKey = PGInputInvariantKey(source);
    if(sourceKey == nil || [beforeTops[sourceKey] count] != 1 || [afterTops[sourceKey] count] != 1) return NO;
    NSInteger targetDelta = [afterTops[sourceKey][0] integerValue] - [beforeTops[sourceKey][0] integerValue];
    if(targetDelta >= 0 || targetDelta < -400) return NO;
    for(NSString *key in beforeTops)
    {
        NSArray<NSNumber *> *a = [beforeTops[key] sortedArrayUsingSelector:@selector(compare:)];
        NSArray<NSNumber *> *b = [afterTops[key] sortedArrayUsingSelector:@selector(compare:)];
        if(a.count != b.count) return NO;
        for(NSUInteger i = 0; i < a.count; i++)
        {
            NSInteger dy = b[i].integerValue - a[i].integerValue;
            BOOL fixed = labs(dy) <= 2;
            BOOL shifted = labs(dy - targetDelta) <= 2;
            if(!fixed && !shifted) return NO;
        }
    }
    return YES;
}

static BOOL PGInputStillPresent(PGElementNode *source, NSArray<PGElementNode *> *nodes)
{
    NSUInteger matches = 0;
    for(PGElementNode *node in [PGElementNode flattenedNodes:nodes])
    {
        if(![(node.type ?: @"") isEqual:source.type ?: @""] ||
           ![(node.identifier ?: @"") isEqual:source.identifier ?: @""] ||
           ![(node.label ?: @"") isEqual:source.label ?: @""]) continue;
        // No public editable/focus claim is inferred from these attributes.
        if(!node.visible || (node.enabled != nil && !node.enabled.boolValue) ||
           node.rect.width <= 0 || node.rect.height <= 0) return NO;
        matches++;
    }
    return matches == 1;
}

@implementation PGInputReadiness
{
    NSTimeInterval (^_clock)(void);
    NSTimeInterval _started;
    BOOL _waited;
}
+ (NSString *)denialForFocusPoint:(CGPoint)point operate:(PGOperate *)operate nodes:(NSArray<PGElementNode *> *)nodes
{
    PGElementNode *source = [PGElementQuery nodeForOperate:operate inNodes:nodes];
    if(source == nil || !PGInputType(source.type)) return nil;
    for(PGElementNode *other in [PGElementNode flattenedNodes:nodes])
    {
        if(other == source || !(other.clickable || other.interactive) || other.rect.width <= 0 || other.rect.height <= 0) continue;
        NSString *type = other.type.lowercaseString;
        BOOL container = !PGInputType(type) && ([type containsString:@"scroll"] || [type containsString:@"table"] ||
            [type containsString:@"collection"] || [type isEqual:@"cell"] || [type isEqual:@"view"] || [type isEqual:@"other"]);
        BOOL ancestor = NO;
        for(PGElementNode *descendant in [PGElementNode flattenedNodes:other.children])
            if(descendant == source) { ancestor = YES; break; }
        if(container && ancestor && other.rect.width * (double)other.rect.height > source.rect.width * (double)source.rect.height * 1.1) continue;
        CGRect rect = CGRectMake(other.rect.left, other.rect.top, other.rect.width, other.rect.height);
        // This only rejects ambiguous source-time routing. It never claims
        // that the other control actually received the previous touch.
        if(CGRectContainsPoint(rect, point)) return @"input_focus_covered";
    }
    return nil;
}
- (instancetype)init
{
    return [self initWithClock:^NSTimeInterval { return NSProcessInfo.processInfo.systemUptime; }];
}
- (instancetype)initWithClock:(NSTimeInterval (^)(void))clock
{
    self = [super init];
    if(self) _clock = [clock copy];
    return self;
}
- (BOOL)hasExpired
{
    NSTimeInterval elapsed = _clock() - _started;
    return _waited && (elapsed < 0 || elapsed >= 1.0);
}
- (PGInputReadinessResult)prepareInApplication:(XCUIApplication *)application operate:(PGOperate *)operate
    nodes:(NSArray<PGElementNode *> *)nodes resolveElement:(BOOL)resolveElement
    injection:(PGInjectionGuard *)injection timing:(PGActionTiming *)timing
    log:(PGEventLog *)log executionID:(NSString *)executionID
{
    NSTimeInterval started = _clock();
    _started = started;
    _waited = NO;
    __block NSUInteger attempts = 0, sourceReads = 0;
    PGInputReadinessResult (^finish)(PGInputReadinessResult, NSString *) = ^PGInputReadinessResult(PGInputReadinessResult result, NSString *reason) {
        [log recordEventType:@"input_readiness" fields:@{
            @"execution_id": executionID ?: @"", @"reason": reason, @"attempts": @(attempts),
            @"source_reads": @(sourceReads), @"elapsed_ms": @((NSInteger)(MAX(0, _clock() - started) * 1000)),
            @"phase": timing.currentPhase ?: @"", @"focus": @"unverified", @"editable": @"unknown"}];
        return result;
    };
    @try
    {
    [timing beginPhase:@"keyboard_query"];
    if(application.keyboards.firstMatch.exists) return finish(PGInputReadinessReady, @"ready_immediate");
    _waited = YES;
    PGElementNode *source = [PGElementQuery nodeForOperate:operate inNodes:nodes];
    NSDictionary *page = PGInputPage(nodes);
    if(source == nil || !PGInputType(source.type) || page == nil || !PGInputStillPresent(source, nodes))
        return finish(PGInputReadinessUnavailable, @"source_unverified");

    // Both a wall-clock and an observation bound: a slow synchronous XCTest
    // query cannot be interrupted, but it cannot grant a late injection.
    NSString *(^check)(void) = ^NSString * {
        if(![injection allowsPreparationForOperate:operate nodes:nodes resolveElement:resolveElement]) return @"ownership_lost";
        NSTimeInterval elapsed = _clock() - started;
        if(elapsed < 0 || elapsed >= 1.0) return @"wait_budget";
        [timing beginPhase:@"input_source_query"];
        BOOL outside = NO;
        sourceReads++;
        NSArray *fresh = [PGSnapshotTree nodesFromApplication:application pageName:NULL outsideApp:&outside];
        if(outside) return @"outside";
        BOOL pageSame = [page isEqual:PGInputPage(fresh)] || PGInputPageShiftedOnlyForKeyboard(nodes, fresh, source);
        if(!pageSame || !PGInputStillPresent(source, fresh)) return @"source_changed";
        // Snapshot/diagnostic latency is inside the same budget. Check ownership
        // again after it, before starting another public keyboard wait.
        if(![injection allowsPreparationForOperate:operate nodes:nodes resolveElement:resolveElement]) return @"ownership_lost";
        elapsed = _clock() - started;
        return elapsed < 0 || elapsed >= 1.0 ? @"wait_budget" : nil;
    };
    for(attempts = 0; attempts < 4;)
    {
        NSString *denial = check();
        if([denial isEqual:@"wait_budget"])
        {
            [timing beginPhase:@"keyboard_query"];
            return finish(PGInputReadinessUnavailable, @"keyboard_wait_budget");
        }
        if(denial != nil) return finish(PGInputReadinessCancelled, denial);
        [timing beginPhase:@"keyboard_query"];
        NSTimeInterval remaining = 1.0 - (_clock() - started);
        if(remaining <= 0 || remaining > 1.0) return finish(PGInputReadinessUnavailable, @"keyboard_wait_budget");
        attempts++;
        BOOL ready = [application.keyboards.firstMatch waitForExistenceWithTimeout:MIN(0.2, remaining)];
        denial = check();
        if(!ready && [denial isEqual:@"wait_budget"])
        {
            [timing beginPhase:@"keyboard_query"];
            return finish(PGInputReadinessUnavailable, @"keyboard_wait_budget");
        }
        if(denial != nil) return finish(PGInputReadinessCancelled, denial);
        if(ready) return finish(PGInputReadinessReady, @"ready_after_wait");
    }
    [timing beginPhase:@"keyboard_query"];
    return finish(PGInputReadinessUnavailable, @"keyboard_unavailable");
    }
    @catch(NSException *exception)
    {
        // Diagnostics must never replace or swallow the transport exception.
        @try { finish(PGInputReadinessUnavailable, @"readiness_query_failed"); }
        @catch(NSException *diagnosticException) { }
        @throw;
    }
}
@end
