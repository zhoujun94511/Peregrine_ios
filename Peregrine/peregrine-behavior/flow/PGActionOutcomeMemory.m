#import "PGActionOutcomeMemory.h"
#import "PGOperate.h"
#import "PGProtectedExcursion.h"
#import <CommonCrypto/CommonDigest.h>
#import <math.h>

static BOOL PGOutcomeInput(PGElementNode *node)
{
    NSString *type = node.type.lowercaseString;
    return [type containsString:@"field"] || [type containsString:@"textview"] || [type containsString:@"search"];
}

static BOOL PGOutcomeValued(PGElementNode *node)
{
    NSString *type = node.type.lowercaseString;
    return PGOutcomeInput(node) || [type containsString:@"switch"] || [type containsString:@"slider"] ||
        [type containsString:@"stepper"] || [type containsString:@"picker"];
}

static NSString *PGOutcomeFamily(PGElementNode *node)
{
    NSString *type = node.type.lowercaseString;
    if(node.scrollable || [type containsString:@"scroll"] || [type containsString:@"table"] ||
       [type containsString:@"collection"]) return nil;
    return PGOutcomeInput(node) ? @"TYPE" : @"ACTIVATE";
}

static BOOL PGOutcomeOrdinary(PGOperate *operate)
{
    NSString *act = operate.act.uppercaseString;
    return [@[@"CLICK", @"DOUBLE_TAP", @"LONG_PRESS", @"TYPE"] containsObject:act ?: @""];
}

static NSArray<NSNumber *> *PGOutcomeRect(PGElementRect rect)
{
    return @[@(rect.left), @(rect.top), @(rect.width), @(rect.height)];
}

// Tight, anchored tolerance, rather than buckets that merge adjacent unnamed controls
// or migrate after a series of small movements. Large moves/scaling are unknown.
static BOOL PGOutcomeNear(NSArray<NSNumber *> *a, NSArray<NSNumber *> *b)
{
    if(a.count != 4 || b.count != 4 || a[2].doubleValue <= 0 || a[3].doubleValue <= 0 ||
       b[2].doubleValue <= 0 || b[3].doubleValue <= 0) return NO;
    for(NSUInteger i = 0; i < 4; i++)
    {
        double tolerance = MIN(4.0, MIN(a[i % 2 + 2].doubleValue, b[i % 2 + 2].doubleValue) * 0.1);
        if(fabs(a[i].doubleValue - b[i].doubleValue) > tolerance) return NO;
    }
    return YES;
}

typedef NS_ENUM(NSUInteger, PGOutcomeComparison) {
    PGOutcomeUnknown, PGOutcomeEqual, PGOutcomeChanged
};

@interface PGActionOutcomeMemory ()
@property (nonatomic) NSUInteger capacity;
@property (nonatomic, copy) NSString *salt;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSMutableDictionary *> *entries;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSMutableSet<NSString *> *> *entryBuckets;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSMutableArray<NSNumber *> *> *toggleValueChanges;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSNumber *> *toggleCooldowns;
@property (nonatomic, strong) NSMutableArray<NSString *> *lru;
@property (nonatomic, strong) NSMutableArray<NSDictionary *> *events;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSNumber *> *droppedCounts;
@property (nonatomic, strong) NSMutableSet<NSString *> *avoidedKeys;
@property (nonatomic, copy) NSDictionary *current;
@property (nonatomic, copy) NSDictionary *pending;
@property (nonatomic, strong) NSMapTable<PGElementNode *, NSDictionary *> *nodeDescriptors;
@property (nonatomic, strong) PGProtectedExcursion *excursion;
@property (nonatomic) NSUInteger ordinaryObservation;
@property (nonatomic, copy) NSTimeInterval (^clock)(void);
@property (nonatomic, copy) NSDictionary *recent;
@property (nonatomic) NSTimeInterval recentFinishedAt;
@property (nonatomic) NSTimeInterval externalStartedAt;
@end

@implementation PGActionOutcomeMemory

- (instancetype)init
{
    return [self initWithCapacity:128];
}

- (instancetype)initWithCapacity:(NSUInteger)capacity
{
    return [self initWithCapacity:capacity clock:^NSTimeInterval { return NSProcessInfo.processInfo.systemUptime; }];
}

- (instancetype)initWithCapacity:(NSUInteger)capacity clock:(NSTimeInterval (^)(void))clock
{
    self = [super init];
    if(self)
    {
        _capacity = MAX((NSUInteger)1, MIN(capacity, (NSUInteger)512));
        _salt = NSUUID.UUID.UUIDString;
        _entries = [NSMutableDictionary dictionary];
        _entryBuckets = [NSMutableDictionary dictionary];
        _toggleValueChanges = [NSMutableDictionary dictionary];
        _toggleCooldowns = [NSMutableDictionary dictionary];
        _lru = [NSMutableArray array];
        _events = [NSMutableArray array];
        _droppedCounts = [NSMutableDictionary dictionary];
        _avoidedKeys = [NSMutableSet set];
        _excursion = [PGProtectedExcursion new];
        _clock = [clock copy];
    }
    return self;
}

- (NSString *)digest:(id)parts
{
    NSData *json = [NSJSONSerialization dataWithJSONObject:@[self.salt, parts] options:0 error:NULL];
    unsigned char bytes[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(json.bytes, (CC_LONG)json.length, bytes);
    static const char hexDigits[16] = "0123456789abcdef";
    char buf[2 + CC_SHA256_DIGEST_LENGTH * 2];
    buf[0] = 'h'; buf[1] = ':';
    for(NSUInteger i = 0; i < CC_SHA256_DIGEST_LENGTH; i++)
    {
        buf[2 + i * 2] = hexDigits[(bytes[i] >> 4) & 0x0F];
        buf[2 + i * 2 + 1] = hexDigits[bytes[i] & 0x0F];
    }
    return [[NSString alloc] initWithBytes:buf length:sizeof(buf) encoding:NSASCIIStringEncoding];
}

- (void)event:(NSString *)stage reason:(NSString *)reason context:(NSDictionary *)context
{
    NSMutableDictionary *event = [@{@"stage": stage, @"reason": reason} mutableCopy];
    for(NSString *key in @[@"page_key", @"action_key", @"count", @"scene", @"cooldown_observations",
                           @"execution_id", @"association", @"association_age_ms", @"ordinary_count_adjustment"])
        if(context[key] != nil) event[key] = context[key];
    [self.events addObject:event];
    if(self.events.count > 64)
    {
        NSString *droppedStage = self.events.firstObject[@"stage"];
        self.droppedCounts[droppedStage] = @([self.droppedCounts[droppedStage] unsignedIntegerValue] + 1);
        [self.events removeObjectAtIndex:0];
    }
}

- (NSArray<NSDictionary *> *)drainEvents
{
    NSMutableArray *result = [self.events mutableCopy];
    if(self.droppedCounts.count > 0)
    {
        NSMutableDictionary *counts = [NSMutableDictionary dictionary];
        for(NSString *stage in @[@"observed_progress", @"no_progress", @"interrupted", @"avoided"])
            counts[stage] = self.droppedCounts[stage] ?: @0;
        for(NSString *stage in @[@"protected_entered", @"protected_return", @"protected_transition", @"protected_avoided", @"no_progress_reclassified", @"content_changed", @"toggle_cooldown"])
            if(self.droppedCounts[stage] != nil) counts[stage] = self.droppedCounts[stage];
        [result addObject:@{@"stage": @"buffer_overflow", @"dropped_counts": counts}];
    }
    [self.events removeAllObjects];
    [self.droppedCounts removeAllObjects];
    return result;
}

- (void)interruptReason:(NSString *)reason
{
    if(self.pending != nil) [self event:@"interrupted" reason:reason context:self.pending];
    if(self.excursion.origin != nil) [self event:@"interrupted" reason:reason context:self.excursion.origin];
    [self.excursion clear];
    self.pending = nil;
    self.current = nil;
    self.nodeDescriptors = nil;
    self.recent = nil;
    [self.avoidedKeys removeAllObjects];
}

- (void)softenAvoidedOnRestart
{
    for(NSString *key in [self.entries.allKeys copy])
    {
        NSDictionary *entry = self.entries[key];
        if([entry[@"count"] integerValue] >= 3)
        {
            NSMutableDictionary *softened = [entry mutableCopy];
            softened[@"count"] = @2;
            self.entries[key] = softened;
            [self.avoidedKeys removeObject:key];
        }
    }
}

- (void)interrupt
{
    [self interruptReason:@"boundary"];
}

- (void)observeProtectedScene:(NSString *)scene
{
    self.recent = nil;
    NSDictionary *origin = self.excursion.origin ?: self.pending;
    BOOL entering = self.excursion.origin == nil;
    if([self.excursion observeScene:scene origin:self.pending])
    {
        if(entering)
        {
            NSMutableDictionary *context = [origin mutableCopy];
            context[@"scene"] = scene;
            [self event:@"protected_entered" reason:@"recognized_gate" context:context];
        }
    }
    else if(origin != nil) [self event:@"interrupted" reason:@"protected_boundary_or_budget" context:origin];
    self.pending = nil;
    self.current = nil;
    self.nodeDescriptors = nil;
    [self.avoidedKeys removeAllObjects];
}

- (BOOL)holdProtectedReturnForScene:(NSString *)scene
{
    if(self.excursion.origin == nil || ![self.excursion.scene isEqual:scene] ||
       ![self.excursion observeScene:scene origin:nil])
    {
        [self interruptReason:@"protected_verification_boundary_or_budget"];
        return NO;
    }
    self.recent = nil;
    self.pending = nil;
    self.current = nil;
    self.nodeDescriptors = nil;
    [self.avoidedKeys removeAllObjects];
    return YES;
}

- (BOOL)holdExternalReturn
{
    NSTimeInterval age = self.clock() - self.externalStartedAt;
    if(![self.excursion.scene isEqual:@"external_process"] || !isfinite(age) || age < 0 || age > 12 ||
       ![self.excursion observeExternalOrigin:nil])
    {
        [self interruptReason:@"external_boundary_or_budget"];
        return NO;
    }
    self.current = nil;
    self.nodeDescriptors = nil;
    [self.avoidedKeys removeAllObjects];
    return YES;
}

- (BOOL)observeExternalProcess
{
    if([self.excursion.scene isEqual:@"external_process"]) return [self holdExternalReturn];
    NSDictionary *origin = self.recent;
    NSTimeInterval age = self.clock() - self.recentFinishedAt;
    if(self.excursion.origin != nil || origin == nil || !isfinite(age) || age < 0 || age > 2 ||
       ![origin[@"before"][@"value_state"][@"known"] boolValue])
    {
        [self interruptReason:@"unconfirmed_external_origin"];
        return NO;
    }
    NSMutableDictionary *context = [origin mutableCopy];
    context[@"association"] = @"recent_execution_without_intervening_injection";
    context[@"association_age_ms"] = @((NSInteger)(age * 1000));
    if(![self.excursion observeExternalOrigin:context])
    {
        [self interruptReason:@"external_boundary_or_budget"];
        return NO;
    }
    self.externalStartedAt = self.clock();
    self.recent = nil;
    self.pending = nil;
    self.current = nil;
    self.nodeDescriptors = nil;
    [self.avoidedKeys removeAllObjects];
    context[@"scene"] = @"external_process";
    [self event:@"protected_entered" reason:@"known_background_association" context:context];
    return YES;
}

- (void)storeEntry:(NSMutableDictionary *)entry
{
    [entry removeObjectForKey:@"before"];
    self.entries[entry[@"action_key"]] = entry;
    NSString *bucket = entry[@"bucket"];
    if(self.entryBuckets[bucket] == nil) self.entryBuckets[bucket] = [NSMutableSet set];
    [self.entryBuckets[bucket] addObject:entry[@"action_key"]];
    [self touch:entry[@"action_key"]];
    while(self.lru.count > self.capacity) [self removeEntry:self.lru.firstObject];
}

// Cell subtree labels distinguish reused child IDs even when the cell itself has no
// label (e.g. a static row title plus identical accessory buttons). Values are excluded.
- (NSString *)cellContext:(PGElementNode *)node
{
    NSMutableArray *labels = [NSMutableArray array];
    for(PGElementNode *child in [PGElementNode flattenedNodes:@[node]])
        if(child.visible && child.label.length > 0) [labels addObject:[self digest:child.label]];
    return [self digest:@[node.identifier ?: @"", [labels sortedArrayUsingSelector:@selector(compare:)]]];
}

- (void)appendNodes:(NSArray<PGElementNode *> *)nodes
           context:(NSString *)context
              into:(NSMutableArray<NSDictionary *> *)descriptors
               map:(NSMapTable<PGElementNode *, NSDictionary *> *)map
{
    for(PGElementNode *node in nodes)
    {
        NSString *row = context;
        if([node.type.lowercaseString containsString:@"cell"])
            row = [self digest:@[context, [self cellContext:node]]];
        BOOL control = node.visible && (node.clickable || node.interactive || PGOutcomeInput(node));
        BOOL semantic = node.identifier.length > 0 || node.label.length > 0;
        if(node.visible && (semantic || control || PGOutcomeValued(node)))
        {
            NSString *identity = [self digest:@[node.type ?: @"", node.identifier ?: @"", node.label ?: @"", row,
                @(node.clickable), @(node.interactive), @(node.scrollable)]];
            NSMutableDictionary *descriptor = [@{
                @"identity": identity, @"rect": PGOutcomeRect(node.rect),
                @"anonymous": @(!semantic), @"control": @(control), @"family": PGOutcomeFamily(node) ?: @"",
                @"id": node.identifier.length > 0 ? [self digest:node.identifier] : @"",
                @"label": node.label.length > 0 ? [self digest:node.label] : @"",
                @"type": [self digest:node.type ?: @""],
                @"value": node.value != nil ? [self digest:node.value] : @"",
                @"valued": @(PGOutcomeValued(node))
            } mutableCopy];
            [descriptors addObject:descriptor];
            [map setObject:descriptor forKey:node];
        }
        [self appendNodes:node.children context:row into:descriptors map:map];
    }
}

- (NSDictionary *)snapshot:(NSArray<PGElementNode *> *)nodes
              activityKey:(NSString *)activityKey
                      map:(NSMapTable<PGElementNode *, NSDictionary *> *)map
{
    NSMutableArray<NSDictionary *> *targets = [NSMutableArray array];
    [self appendNodes:nodes context:@"" into:targets map:map];
    if(targets.count == 0) return nil;
    NSMutableArray *shape = [NSMutableArray array];
    NSMutableDictionary<NSString *, NSMutableArray *> *groups = [NSMutableDictionary dictionary];
    for(NSDictionary *target in targets)
    {
        NSString *identity = target[@"identity"];
        [shape addObject:identity]; // Preserve multiplicity, ignore tree ordering/path/coordinates.
        if(groups[identity] == nil) groups[identity] = [NSMutableArray array];
        [groups[identity] addObject:target];
    }
    NSMutableArray *namedValues = [NSMutableArray array];
    NSMutableArray *geometricValueKeys = [NSMutableArray array];
    NSMutableDictionary *geometricValues = [NSMutableDictionary dictionary];
    BOOL valuesKnown = YES;
    for(NSString *identity in [groups.allKeys sortedArrayUsingSelector:@selector(compare:)])
    {
        NSArray *group = groups[identity];
        BOOL geometric = group.count > 1 || [group.firstObject[@"anonymous"] boolValue];
        for(NSMutableDictionary *target in group)
        {
            target[@"geometric"] = @(geometric);
            // Only anonymous/duplicate identities require geometry, once per snapshot.
            NSUInteger near = 0;
            if(geometric)
                for(NSDictionary *other in group)
                    if(PGOutcomeNear(target[@"rect"], other[@"rect"])) near++;
            target[@"geometry_unique"] = @(!geometric || near == 1);
            if([target[@"valued"] boolValue] &&
               ([target[@"value"] length] == 0 || ![target[@"geometry_unique"] boolValue])) valuesKnown = NO;
        }
        if([group.firstObject[@"valued"] boolValue])
        {
            if(geometric)
            {
                geometricValues[identity] = group;
                NSMutableArray *keys = [NSMutableArray array];
                for(NSDictionary *target in group)
                    [keys addObject:[self digest:@[identity, target[@"rect"], target[@"value"]]]];
                [geometricValueKeys addObjectsFromArray:[keys sortedArrayUsingSelector:@selector(compare:)]];
            }
            else [namedValues addObject:@[identity, group.firstObject[@"value"]]];
        }
    }
    // A nil transport value is unknown; an actual empty field has a salted digest.
    // Named value states compare in O(1) during selection. Geometry is retained only
    // for valued anonymous/duplicate groups so jitter can use the anchored tolerance.
    NSDictionary *valueState = @{@"known": @(valuesKnown), @"named_key": [self digest:namedValues],
        @"key": [self digest:@[namedValues, geometricValueKeys]], @"groups": geometricValues};
    return @{@"activity_key": activityKey,
             @"page_key": [self digest:@[activityKey, [shape sortedArrayUsingSelector:@selector(compare:)]]],
             @"targets": targets, @"groups": groups, @"value_state": valueState};
}

// Return corresponding targets in a's order. Each geometry must have exactly one
// counterpart in both directions; tree order and value sorting cannot establish it.
- (NSArray<NSDictionary *> *)pairGroup:(NSArray<NSDictionary *> *)a with:(NSArray<NSDictionary *> *)b
{
    if(a.count == 0 || a.count != b.count) return nil;
    if(![a.firstObject[@"geometric"] boolValue] && ![b.firstObject[@"geometric"] boolValue]) return b;
    NSMutableArray *paired = [NSMutableArray array];
    NSMutableIndexSet *used = [NSMutableIndexSet indexSet];
    for(NSDictionary *target in a)
    {
        NSUInteger found = NSNotFound;
        for(NSUInteger i = 0; i < b.count; i++)
            if(PGOutcomeNear(target[@"rect"], b[i][@"rect"]))
            {
                if(found != NSNotFound) return nil;
                found = i;
            }
        if(found == NSNotFound || [used containsIndex:found]) return nil;
        [used addIndex:found];
        [paired addObject:b[found]];
    }
    return paired;
}

- (PGOutcomeComparison)compareGroups:(NSDictionary *)a to:(NSDictionary *)b allowUnknownValues:(BOOL)allowUnknown
{
    if(a.count != b.count) return PGOutcomeUnknown;
    BOOL changed = NO, unknown = NO;
    for(NSString *identity in a)
    {
        NSArray *left = a[identity], *right = [self pairGroup:left with:b[identity]];
        if(right == nil) { unknown = YES; continue; }
        for(NSUInteger i = 0; i < left.count; i++)
        {
            NSDictionary *x = left[i], *y = right[i];
            BOOL equal = [x[@"value"] isEqual:y[@"value"]];
            if([x[@"value"] length] == 0 || [y[@"value"] length] == 0)
            {
                if(!equal || (!allowUnknown && [x[@"valued"] boolValue])) unknown = YES;
            }
            else if(!equal) changed = YES;
        }
    }
    return unknown ? PGOutcomeUnknown : (changed ? PGOutcomeChanged : PGOutcomeEqual);
}

- (BOOL)sameValueState:(NSDictionary *)a as:(NSDictionary *)b
{
    return [a[@"known"] boolValue] && [b[@"known"] boolValue] &&
        [a[@"named_key"] isEqual:b[@"named_key"]] &&
        [self compareGroups:a[@"groups"] to:b[@"groups"] allowUnknownValues:NO] == PGOutcomeEqual;
}

- (NSString *)bucketForTarget:(NSDictionary *)target page:(NSDictionary *)page
{
    return [NSString stringWithFormat:@"%@|%@|%@", page[@"page_key"], target[@"identity"], target[@"family"]];
}

- (void)removeEntry:(NSString *)key
{
    NSString *bucket = self.entries[key][@"bucket"];
    if(bucket != nil)
    {
        [self.entryBuckets[bucket] removeObject:key];
        if(self.entryBuckets[bucket].count == 0) [self.entryBuckets removeObjectForKey:bucket];
    }
    [self.entries removeObjectForKey:key];
    [self.lru removeObject:key];
}

- (void)touch:(NSString *)key
{
    [self.lru removeObject:key];
    [self.lru addObject:key];
}

- (NSDictionary *)entryForTarget:(NSDictionary *)target page:(NSDictionary *)page
{
    NSMutableArray *matches = [NSMutableArray array];
    for(NSString *key in self.entryBuckets[[self bucketForTarget:target page:page]])
    {
        NSDictionary *entry = self.entries[key];
        if(![self sameValueState:entry[@"value_state"] as:page[@"value_state"]]) continue;
        if([entry[@"geometric"] boolValue] && !PGOutcomeNear(entry[@"rect"], target[@"rect"])) continue;
        [matches addObject:entry];
    }
    if(matches.count != 1) return nil;
    NSDictionary *entry = matches.firstObject;
    [self touch:entry[@"action_key"]];
    return entry;
}

- (NSDictionary *)contextForTarget:(NSDictionary *)target page:(NSDictionary *)page
{
    NSDictionary *existing = [self entryForTarget:target page:page];
    if(existing != nil) return existing;
    BOOL geometric = [target[@"geometric"] boolValue];
    NSString *actionKey = [self digest:@[page[@"page_key"], target[@"identity"], target[@"family"],
                                        geometric ? target[@"rect"] : @[], page[@"value_state"][@"key"]]];
    return @{@"page_key": page[@"page_key"], @"action_key": actionKey,
             @"identity": target[@"identity"], @"family": target[@"family"],
             @"rect": target[@"rect"], @"geometric": @(geometric),
             @"bucket": [self bucketForTarget:target page:page], @"value_state": page[@"value_state"]};
}

- (void)observeNodes:(NSArray<PGElementNode *> *)nodes activity:(NSString *)activity readable:(BOOL)readable
{
    [self.avoidedKeys removeAllObjects];
    if(!readable || nodes.count == 0 || activity.length == 0)
    {
        [self interruptReason:@"unreadable_observation"];
        return;
    }
    NSMapTable *map = [NSMapTable weakToStrongObjectsMapTable];
    NSDictionary *next = [self snapshot:nodes activityKey:[self digest:activity] map:map];
    if(next == nil)
    {
        [self interruptReason:@"empty_semantics"];
        return;
    }
    if([self.excursion.scene isEqual:@"external_process"])
    {
        NSTimeInterval age = self.clock() - self.externalStartedAt;
        if(!isfinite(age) || age < 0 || age > 12) [self interruptReason:@"external_boundary_or_budget"];
        // An ordinary return is not another protected observation. In particular
        // it may settle after the 32nd permitted protected observation.
    }
    self.ordinaryObservation++;
    NSDictionary *excursion = self.excursion.origin;
    NSString *scene = self.excursion.scene;
    [self.excursion clear];
    NSDictionary *pending = excursion ?: self.pending;
    self.pending = nil; // Exactly one observation can settle an execution.
    if(pending != nil)
    {
        NSDictionary *before = pending[@"before"];
        BOOL changed = ![before[@"page_key"] isEqual:next[@"page_key"]];
        PGOutcomeComparison comparison = changed ? PGOutcomeChanged :
            [self compareGroups:before[@"groups"] to:next[@"groups"] allowUnknownValues:NO];
        changed = comparison == PGOutcomeChanged;
        if(excursion != nil)
        {
            NSMutableDictionary *context = [pending mutableCopy];
            context[@"scene"] = scene;
            if(comparison == PGOutcomeEqual && [self sameValueState:before[@"value_state"] as:next[@"value_state"]])
            {
                // A single early unchanged frame may precede an asynchronous
                // external launch. Reclassify only this execution's contribution,
                // never restore an older dictionary over unrelated confirmed work.
                BOOL revision = [scene isEqual:@"external_process"] && pending[@"settled_count"] != nil;
                NSDictionary *stored = self.entries[pending[@"action_key"]];
                if(revision && (![stored[@"count_execution_id"] isEqual:pending[@"execution_id"]] ||
                                ![stored[@"count"] isEqual:pending[@"settled_count"]]))
                {
                    [self event:@"interrupted" reason:@"external_history_changed" context:context];
                    self.current = next;
                    self.nodeDescriptors = map;
                    self.recent = nil;
                    return;
                }
                if(revision)
                {
                    NSInteger delta = [pending[@"ordinary_delta"] integerValue];
                    context[@"count"] = @([stored[@"count"] integerValue] - delta);
                    context[@"ordinary_count_adjustment"] = @(-delta);
                    [self event:@"no_progress_reclassified" reason:@"confirmed_external_return" context:context];
                    [context removeObjectForKey:@"settled_count"];
                    [context removeObjectForKey:@"ordinary_delta"];
                }
                NSUInteger count = MIN((NSUInteger)3, [pending[@"protected_count"] unsignedIntegerValue] + 1);
                NSUInteger cooldown = 8 << (count - 1);
                context[@"protected_count"] = @(count);
                context[@"retry_after"] = @(self.ordinaryObservation + cooldown);
                context[@"cooldown_observations"] = @(cooldown);
                [self storeEntry:context];
                [self event:@"protected_return" reason:@"returned_to_origin" context:context];
            }
            else if(changed)
            {
                [self removeEntry:pending[@"action_key"]];
                [self event:@"protected_transition" reason:@"different_ordinary_observation" context:context];
            }
            else [self event:@"interrupted" reason:@"ambiguous_protected_return" context:context];
            self.recent = nil;
        }
        else if([self.planningOutcome[@"execution_id"] isEqual:pending[@"execution_id"]] &&
                [self.planningOutcome[@"result"] isEqual:@"awaiting_observation"])
        {
            // Planning needs a second stable destination capture. Retain the
            // original receipt instead of settling a raw early tree change.
            self.pending=pending;self.current=next;self.nodeDescriptors=map;return;
        }
        else if([self.planningOutcome[@"execution_id"] isEqual:pending[@"execution_id"]] &&
                [@[@"content_changed",@"unknown"] containsObject:self.planningOutcome[@"result"]])
        {
            self.recent=nil;
            if([self.planningOutcome[@"result"] isEqual:@"content_changed"] && pending[@"action_key"] != nil)
            {
                NSMutableDictionary *entry = [(self.entries[pending[@"action_key"]] ?: pending) mutableCopy];
                NSUInteger repeats = [entry[@"content_changed_count"] unsignedIntegerValue] + 1;
                if(repeats >= 3)
                {
                    entry[@"content_changed_count"] = @0;
                    entry[@"content_retry_after"] = @(self.ordinaryObservation + 8);
                }
                else
                {
                    entry[@"content_changed_count"] = @(repeats);
                }
                [self storeEntry:entry];
            }
            [self event:@"content_changed" reason:@"shared_observation_not_navigation" context:pending];
        }
        else if(changed)
        {
            self.recent = nil;
            [self removeEntry:pending[@"action_key"]];
            NSString *bucket = pending[@"bucket"];
            if(bucket.length > 0 &&
               [self.planningOutcome[@"execution_id"] isEqual:pending[@"execution_id"]] &&
               [self.planningOutcome[@"result"] isEqual:@"value_changed"])
            {
                NSMutableArray<NSNumber *> *window = self.toggleValueChanges[bucket] ?: [NSMutableArray array];
                NSUInteger cutoff = self.ordinaryObservation > 6 ? self.ordinaryObservation - 6 : 0;
                [window filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSNumber *step, NSDictionary *bindings) {
                    return step.unsignedIntegerValue >= cutoff;
                }]];
                [window addObject:@(self.ordinaryObservation)];
                if(self.toggleValueChanges[bucket] == nil && self.toggleValueChanges.count >= self.capacity) [self.toggleValueChanges removeAllObjects];
                self.toggleValueChanges[bucket] = window;
                if(window.count >= 2)
                {
                    if(self.toggleCooldowns[bucket] == nil && self.toggleCooldowns.count >= self.capacity) [self.toggleCooldowns removeAllObjects];
                    self.toggleCooldowns[bucket] = @(self.ordinaryObservation + 8);
                    NSMutableDictionary *ctx = [pending mutableCopy];
                    ctx[@"cooldown_observations"] = @8;
                    [self event:@"toggle_cooldown" reason:@"reversible_ping_pong" context:ctx];
                }
            }
            [self event:@"observed_progress" reason:@"semantic_change" context:pending];
        }
        else if(comparison == PGOutcomeUnknown)
        {
            self.recent = nil;
            [self event:@"interrupted" reason:@"ambiguous_observation" context:pending];
        }
        else
        {
            NSMutableDictionary *entry = [pending mutableCopy];
            // The pending context only carries a count for its known value state.
            entry[@"count"] = @(MIN(3, [pending[@"count"] integerValue] + 1));
            entry[@"count_execution_id"] = pending[@"execution_id"];
            NSMutableDictionary *recent = [pending mutableCopy];
            recent[@"settled_count"] = entry[@"count"];
            recent[@"ordinary_delta"] = @([entry[@"count"] integerValue] - [pending[@"count"] integerValue]);
            self.recent = recent;
            [self storeEntry:entry];
            [self event:@"no_progress" reason:@"unchanged_semantics" context:entry];
        }
    }
    else if(self.recent != nil &&
            (![self.recent[@"before"][@"page_key"] isEqual:next[@"page_key"]] ||
             [self compareGroups:self.recent[@"before"][@"groups"] to:next[@"groups"] allowUnknownValues:NO] != PGOutcomeEqual ||
             ![self sameValueState:self.recent[@"before"][@"value_state"] as:next[@"value_state"]]))
        self.recent = nil;
    self.current = next;
    self.nodeDescriptors = map;
}

- (BOOL)avoidTarget:(NSDictionary *)target
{
    if(self.current == nil || target == nil || ![target[@"control"] boolValue] ||
       [target[@"family"] length] == 0) return NO;
    if(![target[@"geometry_unique"] boolValue]) return NO;
    NSString *bucket = [self bucketForTarget:target page:self.current];
    if(self.toggleCooldowns[bucket].unsignedIntegerValue > self.ordinaryObservation)
    {
        if(![self.avoidedKeys containsObject:bucket])
        {
            [self.avoidedKeys addObject:bucket];
            [self event:@"avoided" reason:@"reversible_ping_pong" context:@{@"page_key": self.current[@"page_key"] ?: @"", @"action_key": bucket}];
        }
        return YES;
    }
    NSDictionary *entry = [self entryForTarget:target page:self.current];
    BOOL protectedCooling = [entry[@"retry_after"] unsignedIntegerValue] > self.ordinaryObservation;
    BOOL contentCooling = [entry[@"content_retry_after"] unsignedIntegerValue] > self.ordinaryObservation;
    BOOL avoid = [entry[@"count"] integerValue] >= 3 || protectedCooling || contentCooling;
    if(avoid && ![self.avoidedKeys containsObject:entry[@"action_key"]])
    {
        [self.avoidedKeys addObject:entry[@"action_key"]];
        NSString *stage = protectedCooling ? @"protected_avoided" : @"avoided";
        NSString *reason = protectedCooling ? @"protected_cooldown" : (contentCooling ? @"content_changed_cooldown" : @"confirmed_limit");
        [self event:stage reason:reason context:entry];
    }
    return avoid;
}

- (BOOL)shouldAvoidNode:(PGElementNode *)node
{
    return [self avoidTarget:[self.nodeDescriptors objectForKey:node]];
}

// Semantic queries or a transient selector locator may be used across coordinate
// spaces. A raw geometry fallback is accepted only when the rectangles agree.
- (PGElementNode *)nodeForOperate:(PGOperate *)operate nodes:(NSArray<PGElementNode *> *)nodes
{
    NSArray *flat = [NSOrderedSet orderedSetWithArray:[PGElementNode flattenedNodes:nodes]].array;
    NSMutableArray<PGElementNode *> *candidates = [NSMutableArray array];
    BOOL query = operate.queryIdentifier.length > 0 || operate.queryText.length > 0;
    for(PGElementNode *node in flat)
    {
        if(!node.visible || !(node.clickable || node.interactive || PGOutcomeInput(node))) continue;
        if(operate.queryIdentifier.length > 0 && ![operate.queryIdentifier isEqual:node.identifier]) continue;
        if(operate.queryText.length > 0 && ![operate.queryText isEqual:node.label] && ![operate.queryText isEqual:node.value]) continue;
        if(query) [candidates addObject:node];
    }
    if(query && candidates.count == 1) return candidates.firstObject;
    if(query && candidates.count == 0) return nil;
    NSArray *pool = query ? candidates : flat;
    NSMutableArray *located = [NSMutableArray array];
    if(operate.actionID.length > 0)
    {
        for(PGElementNode *node in pool)
        {
            if(!node.visible || node.path.length == 0) continue;
            NSString *suffix = [NSString stringWithFormat:@"|%@|%@|%@|%@", node.controller ?: @"", node.path, node.type ?: @"", node.identifier ?: @""];
            if([operate.actionID hasSuffix:suffix]) [located addObject:node];
        }
        if(located.count == 1) return located.firstObject;
    }
    [located removeAllObjects];
    NSString *text = [operate.act.uppercaseString isEqual:@"TYPE"] ? @"" : operate.text;
    for(PGElementNode *node in pool)
    {
        if(!node.visible || !(node.clickable || node.interactive || PGOutcomeInput(node))) continue;
        if(text.length > 0 && ![text isEqual:node.label] && ![text isEqual:node.value]) continue;
        if(PGOutcomeNear(PGOutcomeRect(operate.rect), PGOutcomeRect(node.rect))) [located addObject:node];
    }
    return located.count == 1 ? located.firstObject : nil;
}

- (BOOL)shouldAvoidOperate:(PGOperate *)operate
{
    if(!PGOutcomeOrdinary(operate) || self.current == nil) return NO;
    PGElementNode *node = [self nodeForOperate:operate nodes:self.nodeDescriptors.keyEnumerator.allObjects];
    return node != nil && [self shouldAvoidNode:node];
}

- (void)noteExecution:(PGOperate *)operate succeeded:(BOOL)succeeded sourceNodes:(NSArray<PGElementNode *> *)nodes
{
    [self noteExecution:operate succeeded:succeeded sourceNodes:nodes executionID:NSUUID.UUID.UUIDString];
}

- (void)noteExecution:(PGOperate *)operate succeeded:(BOOL)succeeded sourceNodes:(NSArray<PGElementNode *> *)nodes executionID:(NSString *)executionID
{
    [self noteExecution:operate succeeded:succeeded sourceNodes:nodes executionID:executionID finishedAt:self.clock()];
}

- (void)noteExecution:(PGOperate *)operate succeeded:(BOOL)succeeded sourceNodes:(NSArray<PGElementNode *> *)nodes executionID:(NSString *)executionID finishedAt:(NSTimeInterval)finishedAt
{
    self.recent = nil; // Every potentially mutating execution replaces the weak source.
    if(self.excursion.origin != nil)
    {
        // An execution without a new ordinary observation still invalidates
        // the previous external/protected origin; it cannot inherit that token.
        [self interruptReason:@"intervening_execution"];
        return;
    }
    if(!succeeded || !PGOutcomeOrdinary(operate))
    {
        BOOL hadPending = self.pending != nil;
        NSDictionary *context = self.current;
        [self interruptReason:succeeded ? @"nonordinary_execution" : @"execution_not_successful"];
        if(!hadPending) [self event:@"interrupted" reason:succeeded ? @"nonordinary_execution" : @"execution_not_successful" context:context];
        return;
    }
    if(self.pending != nil)
    {
        [self interruptReason:@"unobserved_execution"];
        return;
    }
    if(self.current == nil)
    {
        [self event:@"interrupted" reason:@"missing_observation" context:nil];
        return;
    }
    PGElementNode *node = [self nodeForOperate:operate nodes:nodes];
    NSMapTable *map = [NSMapTable weakToStrongObjectsMapTable];
    NSDictionary *source = [self snapshot:nodes activityKey:self.current[@"activity_key"] map:map];
    NSDictionary *target = node != nil ? [map objectForKey:node] : nil;
    if(target == nil || ![target[@"control"] boolValue] || [target[@"family"] length] == 0 || ![source[@"page_key"] isEqual:self.current[@"page_key"]] ||
       [self compareGroups:self.current[@"groups"] to:source[@"groups"] allowUnknownValues:YES] != PGOutcomeEqual)
    {
        NSDictionary *context = self.current;
        [self interruptReason:@"unresolved_source"];
        [self event:@"interrupted" reason:@"unresolved_source" context:context];
        return;
    }
    NSMutableDictionary *pending = [[self contextForTarget:target page:source] mutableCopy];
    [pending removeObjectForKey:@"settled_count"];
    [pending removeObjectForKey:@"ordinary_delta"];
    pending[@"execution_id"] = executionID.length > 0 ? executionID : NSUUID.UUID.UUIDString;
    pending[@"before"] = self.current;
    self.pending = pending;
    self.recent = [pending copy];
    self.recentFinishedAt = finishedAt;
    self.current = nil;
    self.nodeDescriptors = nil;
}
@end
