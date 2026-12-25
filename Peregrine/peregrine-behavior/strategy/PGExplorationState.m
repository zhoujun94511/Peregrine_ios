#import "PGExplorationState.h"
#import <CoreGraphics/CoreGraphics.h>
#import <CommonCrypto/CommonDigest.h>
#import "PGVisibilityEvidence.h"
#import "PGElementGeometry.h"
#import "PGHitTestEvidence.h"
#include <float.h>
#include <math.h>

static const NSUInteger PGPlanningFamilyLimit = 512;
static const NSUInteger PGPlanningTargetLimit = 512;

static NSString *PGPlanningDigest(id parts)
{
    NSData *data = [NSJSONSerialization dataWithJSONObject:parts options:0 error:NULL];
    unsigned char bytes[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, bytes);
    static const char hexDigits[16] = "0123456789abcdef";
    char buf[3 + CC_SHA256_DIGEST_LENGTH * 2];
    buf[0] = 'e'; buf[1] = '1'; buf[2] = ':';
    for(NSUInteger i = 0; i < CC_SHA256_DIGEST_LENGTH; i++)
    {
        buf[3 + i * 2] = hexDigits[(bytes[i] >> 4) & 0x0F];
        buf[3 + i * 2 + 1] = hexDigits[bytes[i] & 0x0F];
    }
    return [[NSString alloc] initWithBytes:buf length:sizeof(buf) encoding:NSASCIIStringEncoding];
}

static BOOL PGPlanningInput(PGElementNode *node)
{
    NSString *type = node.type.lowercaseString ?: @"";
    return [type containsString:@"field"] || [type containsString:@"textview"] || [type containsString:@"search"];
}

static BOOL PGPlanningSelfValueMuted(PGElementNode *node)
{
    if(PGPlanningInput(node)) return YES;
    NSString *type = node.type.lowercaseString ?: @"";
    return [type containsString:@"stepper"] || [type containsString:@"picker"];
}

static BOOL PGPlanningValued(PGElementNode *node)
{
    NSString *type = node.type.lowercaseString ?: @"";
    if(PGPlanningInput(node)) return YES;
    for(NSString *part in @[@"switch", @"slider", @"stepper", @"picker"])
        if([type containsString:part]) return YES;
    return NO;
}

// Continuous progress/playback Sliders update on their own and must not
// invalidate every unrelated button's frontier actionKey on the page.
// Interactive standalone Switches on dense Settings/List/Player pages (without
// form inputs/steppers/pickers, when inside a row Cell or alongside >=3 sibling
// buttons) also must not rewrite every unrelated button's actionKey, while real
// form pages, compact 1-button status probes, and read-only indicators keep full context.
static BOOL PGPlanningFormContextValued(PGElementNode *node, BOOL hasFormAnchor, BOOL denseNonFormPage, BOOL inRow)
{
    NSString *type = node.type.lowercaseString ?: @"";
    if(PGPlanningInput(node)) return YES;
    for(NSString *part in @[@"switch", @"stepper", @"picker"])
    {
        if([type containsString:part])
        {
            if(hasFormAnchor || !(node.clickable || node.interactive)) return YES;
            return !(denseNonFormPage || inRow);
        }
    }
    return NO;
}

static NSArray<NSNumber *> *PGPlanningRect(PGElementNode *node)
{
    return @[@(node.rect.left), @(node.rect.top), @(node.rect.width), @(node.rect.height)];
}

static CGRect PGPlanningFrame(PGElementNode *node)
{
    return CGRectMake(node.rect.left, node.rect.top, node.rect.width, node.rect.height);
}

static BOOL PGPlanningSemanticNode(PGElementNode *node)
{
    return node.visible && node.rect.width > 0 && node.rect.height > 0 &&
        ![PGVisibilityEvidence denialForNode:node] &&
        (node.geometry == nil || (node.geometry.clippedFrame != nil && [node.geometry matchesRect:node.rect])) &&
        (node.hitTest == nil || (node.hitTest.reachable && [node.hitTest matchesGeometry:node.geometry]));
}

static BOOL PGPlanningInRow(PGElementNode *node, NSArray<PGElementNode *> *flat)
{
    for(PGElementNode *cell in flat)
        if(cell.visible && [cell.type.lowercaseString containsString:@"cell"] &&
           CGRectContainsRect(PGPlanningFrame(cell), PGPlanningFrame(node))) return YES;
    return NO;
}

NSArray<NSArray *> *PGExplorationPageAnchors(NSArray<PGElementNode *> *flat)
{
    NSMutableDictionary<NSString *, NSNumber *> *counts = [NSMutableDictionary new];
    for(PGElementNode *node in flat)
        if(node.identifier.length && PGPlanningSemanticNode(node))
            counts[node.identifier] = @([counts[node.identifier] unsignedIntegerValue] + 1);
    NSMutableArray *anchors = [NSMutableArray new];
    NSMutableSet *labels = [NSMutableSet new];
    for(PGElementNode *node in flat)
    {
        // Row text is item identity, not a new list page. Unidentified body
        // text, values and ambiguous IDs cannot become business-page anchors.
        if(![node.type isEqual:@"StaticText"] || node.clickable || node.interactive ||
           !node.label.length || !node.identifier.length || [counts[node.identifier] unsignedIntegerValue] != 1 ||
           !PGPlanningSemanticNode(node) || PGPlanningInRow(node, flat)) continue;
        [anchors addObject:@[node.type, node.identifier, node.controller ?: @"", node.label]];
        [labels addObject:node.label];
    }
    // These texts only corroborate the badge heuristic below. They cannot
    // prove a new page: two static labels may accompany a dynamic caption.
    return labels.count >= 2 ? anchors : @[];
}

NSArray *PGExplorationLabelIdentity(PGElementNode *node, NSArray<PGElementNode *> *flat, BOOL hasPageAnchors)
{
    NSArray *literal = @[@"literal.v1", node.label ?: @""];
    if(!hasPageAnchors || !node.identifier.length || ![node.type.lowercaseString containsString:@"button"] ||
       !node.label.length || node.label.length > 256 || ![node.label hasSuffix:@")"] ||
       !node.value.length || node.value.length > 9 ||
       [node.value rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"0123456789"].invertedSet].location != NSNotFound)
        return literal;
    NSString *suffix = [NSString stringWithFormat:@" (%@)", node.value];
    if(![node.label hasSuffix:suffix]) return literal;
    NSString *prefix = [node.label substringToIndex:node.label.length - suffix.length];
    if([prefix rangeOfCharacterFromSet:NSCharacterSet.letterCharacterSet].location == NSNotFound) return literal;
    NSUInteger count = 0;
    for(PGElementNode *other in flat)
        if(PGPlanningSemanticNode(other) && [other.identifier isEqual:node.identifier]) count++;
    if(count != 1 || PGPlanningInRow(node, flat)) return literal;
    return @[@"value_badge.v1", prefix];
}

static BOOL PGPlanningNear(NSArray<NSNumber *> *a, NSArray<NSNumber *> *b)
{
    for(NSUInteger i = 0; i < 4; i++)
        if(fabsl((long double)a[i].longLongValue - (long double)b[i].longLongValue) > 3) return NO;
    return YES;
}
static BOOL PGPlanningRegionNear(PGElementRect a,PGElementRect b)
{
    return fabsl((long double)a.left-b.left)<=3 && fabsl((long double)a.top-b.top)<=3 &&
        fabsl((long double)a.width-b.width)<=3 && fabsl((long double)a.height-b.height)<=3;
}

static NSComparisonResult PGPlanningCompareRects(NSDictionary *a, NSDictionary *b)
{
    for(NSUInteger i = 0; i < 4; i++)
    {
        NSComparisonResult result = [a[@"rect"][i] compare:b[@"rect"][i]];
        if(result != NSOrderedSame) return result;
    }
    return NSOrderedSame;
}

// Only immutable scalar descriptors enter retained history; never source nodes.
@interface PGPlanningFamily : NSObject
@property (nonatomic, copy) NSString *activity, *exact, *page;
@property (nonatomic, copy) NSDictionary<NSString *, NSArray<NSDictionary *> *> *groups;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSArray<NSDictionary *> *> *targetGroups;
@property (nonatomic) NSUInteger count, targetCount;
@property (nonatomic, copy) NSString *lastKnownValueKey, *lastKnownContextValueKey;
@end
@implementation PGPlanningFamily
@end

@interface PGExplorationContrast ()
@property (nonatomic, copy) NSString *activity;
@property (nonatomic, copy) NSSet<NSString *> *bases;
@end
@implementation PGExplorationContrast
@end

@interface PGExplorationState ()
@property (nonatomic, copy, readwrite) NSString *pageKey, *activity, *contentKey, *valueKey;
@property (nonatomic, readwrite) BOOL valuesKnown;
@property (nonatomic, strong) NSMapTable<PGElementNode *, NSString *> *actionKeys;
@property (nonatomic, strong) NSMapTable<PGElementNode *, NSString *> *probeKeys;
@property (nonatomic, strong, readwrite) PGExplorationContrast *schedulingContrast;
@property (nonatomic, copy) NSDictionary<NSString *, NSString *> *schedulingActions;
@property (nonatomic, copy) NSDictionary<NSString *, NSDictionary *> *pointRegions;
@property (nonatomic, copy) NSDictionary<NSString *,NSString *> *valueFragments;
@end
@implementation PGExplorationState
- (NSString *)actionKeyForNode:(PGElementNode *)node { return [self.actionKeys objectForKey:node]; }
- (NSString *)secondaryProbeKeyForNode:(PGElementNode *)node { return [self.probeKeys objectForKey:node]; }
- (NSDictionary<NSString *,NSString *> *)valueContextForTargetKey:(NSString *)target
{
    if(!self.valuesKnown || self.valueFragments[target]==nil) return nil;
    NSMutableDictionary *others=[self.valueFragments mutableCopy];[others removeObjectForKey:target];
    return @{@"target":self.valueFragments[target],@"others":PGPlanningDigest([[others allValues] sortedArrayUsingSelector:@selector(compare:)])};
}
- (NSDictionary *)pointRegionForActionID:(NSString *)actionID {return self.pointRegions[actionID];}
- (NSDictionary<NSString *,NSNumber *> *)pointPressuresForRecentRegions:(NSArray<NSDictionary *> *)regions
{
    NSMutableDictionary *pressures=[NSMutableDictionary new];
    for(NSString *action in self.pointRegions) pressures[action]=@0;
    for(NSDictionary *before in regions)
    {
        NSString *matched=nil;NSUInteger count=0;
        for(NSString *action in self.pointRegions)
        {
            NSDictionary *current=self.pointRegions[action];
            if([current[@"activity"] isEqual:before[@"activity"]] && [current[@"type"] isEqual:before[@"type"]] &&
               [current[@"controller"] isEqual:before[@"controller"]] && PGPlanningNear(current[@"rect"],before[@"rect"]))
            {matched=action;if(++count>1) break;}
        }
        // Two current controls can each lie within 3pt of an old midpoint,
        // even while they are >3pt apart. Do not spread one event to both.
        if(count==1) pressures[matched]=@([pressures[matched] unsignedIntegerValue]+1);
    }
    return pressures;
}
- (NSSet<NSString *> *)newlyObservedActionIDsComparedWithContrast:(PGExplorationContrast *)before
{
    if(before.bases==nil || ![before.activity isEqual:self.activity] || self.schedulingContrast==nil) return nil;
    NSMutableSet *actions=[NSMutableSet new];
    for(NSString *action in self.schedulingActions)
        if(![before.bases containsObject:self.schedulingActions[action]]) [actions addObject:action];
    return actions;
}
@end

// A small layout affordance may appear/disappear; geometry substitutions cannot
// buy that tolerance. Sparse layouts require complete correspondence.
static BOOL PGPlanningMatches(PGPlanningFamily *family, NSDictionary *groups, NSUInteger count)
{
    NSUInteger common = 0, fixed = 0;
    // A page-family correspondence is weaker than a target correspondence.
    // With a complete semantic multiset and a dominant fixed layout, motion of
    // a few named repeated controls cannot renew every other control's budget.
    // Their individual immutable target anchors below still do not move.
    BOOL coherentMotion = count == family.count && groups.count == family.groups.count;
    for(NSString *base in groups)
    {
        NSArray *old = family.groups[base], *next = groups[base];
        if(old.count == 0) { coherentMotion = NO; continue; }
        if(old.count != next.count) coherentMotion = NO;
        if(old.count == 1 && next.count == 1 &&
           ![old[0][@"geometric"] boolValue] && ![next[0][@"geometric"] boolValue])
        { common++; fixed++; continue; }
        // An ambiguous layout may remain in the family without identifying its
        // individual targets. Action matching below still requires uniqueness.
        BOOL aligned = old.count == next.count;
        for(NSUInteger i = 0; aligned && i < old.count; i++)
            aligned = PGPlanningNear(old[i][@"rect"], next[i][@"rect"]);
        if(aligned) { common += old.count; fixed += old.count; continue; }
        // Anonymous, valued and row-owned controls are not interchangeable
        // layout noise, even when many other anchors happen to match.
        for(NSDictionary *descriptor in old)
            if(![descriptor[@"named_layout"] boolValue]) coherentMotion = NO;
        for(NSDictionary *descriptor in next)
            if(![descriptor[@"named_layout"] boolValue]) coherentMotion = NO;
        for(NSDictionary *target in next)
        {
            NSUInteger forward = 0, reverse = 0;
            NSDictionary *match = nil;
            for(NSDictionary *anchor in old)
                if(PGPlanningNear(target[@"rect"], anchor[@"rect"])) { forward++; match = anchor; }
            if(forward != 1) continue;
            for(NSDictionary *other in next)
                if(PGPlanningNear(other[@"rect"], match[@"rect"])) reverse++;
            if(reverse == 1) common++;
        }
    }
    if(common == count && common == family.count) return YES;
    if(coherentMotion && fixed >= 6 && fixed / (double)MAX(family.count, count) >= .9) return YES;
    return MIN(family.count, count) >= 6 && common >= 6 &&
        family.count + count - 2 * common <= 1 && common / (double)MAX(family.count, count) >= .9;
}

@implementation PGExplorationStateMemory
{
    NSMutableArray<PGPlanningFamily *> *_anchors;
}
- (instancetype)init { if((self = [super init])) _anchors = [NSMutableArray new]; return self; }
- (void)clear { [_anchors removeAllObjects]; }

- (PGExplorationState *)observeNodes:(NSArray<PGElementNode *> *)nodes activity:(NSString *)activity
{
    if(nodes.count == 0) return nil;
    activity = activity ?: @"";
    NSArray<PGElementNode *> *rawFlat = [PGElementNode flattenedNodes:nodes];
    NSArray<PGElementNode *> *flat = [NSOrderedSet orderedSetWithArray:rawFlat].array;
    NSMapTable *decorationOwners = [NSMapTable strongToStrongObjectsMapTable];
    for(PGElementNode *node in flat)
    {
        PGElementNode *owner = [PGNodeOwnership controlOwningRedundantDecoration:node inNodes:rawFlat];
        if(owner) [decorationOwners setObject:owner forKey:node];
    }
    NSArray *pageAnchors = PGExplorationPageAnchors(flat);
    NSMutableArray<PGElementNode *> *cells = [NSMutableArray new];
    NSMutableArray *content = [NSMutableArray new];
    for(PGElementNode *node in flat)
    {
        if(!node.visible || node.rect.width <= 0 || node.rect.height <= 0) continue;
        if([node.type.lowercaseString containsString:@"cell"]) [cells addObject:node];
        if(node.label.length || node.value.length)
            [content addObject:PGPlanningDigest(@[node.type ?: @"", node.identifier ?: @"", node.label ?: @"", node.value ?: @""])];
    }

    // One containment pass, shared by row labels/IDs and all action lookups. The
    // smallest complete cell owns a part in either flat snapshot or nested stub
    // input. Equal-area competing cells are ambiguous, never chosen by order.
    NSMapTable *owners = [NSMapTable strongToStrongObjectsMapTable];
    NSHashTable *ambiguousRows = [NSHashTable hashTableWithOptions:NSPointerFunctionsObjectPointerPersonality];
    NSMapTable *rowParts = [NSMapTable strongToStrongObjectsMapTable];
    for(PGElementNode *cell in cells) [rowParts setObject:[NSMutableArray new] forKey:cell];
    for(PGElementNode *node in flat)
    {
        if(!node.visible || node.rect.width <= 0 || node.rect.height <= 0) continue;
        PGElementNode *owner = nil;
        double smallest = DBL_MAX;
        BOOL ambiguous = NO;
        for(PGElementNode *cell in cells)
        {
            if(!CGRectContainsRect(PGPlanningFrame(cell), PGPlanningFrame(node))) continue;
            double area = cell.rect.width * (double)cell.rect.height;
            if(area < smallest) { owner = cell; smallest = area; ambiguous = NO; }
            else if(area == smallest) ambiguous = YES;
        }
        if(owner == nil) continue;
        [owners setObject:owner forKey:node];
        if(ambiguous) [ambiguousRows addObject:node];
        if((node.identifier.length || node.label.length) && [decorationOwners objectForKey:node] == nil)
            [[rowParts objectForKey:owner] addObject:PGPlanningDigest(@[node.type ?: @"", node.identifier ?: @"", node.label ?: @""])];
    }
    NSMapTable *rowKeys = [NSMapTable strongToStrongObjectsMapTable];
    for(PGElementNode *cell in cells)
    {
        NSArray *parts = [[rowParts objectForKey:cell] sortedArrayUsingSelector:@selector(compare:)];
        [rowKeys setObject:PGPlanningDigest(parts) forKey:cell];
    }

    NSMutableDictionary<NSString *, NSMutableArray<NSDictionary *> *> *groups = [NSMutableDictionary new];
    NSMutableDictionary<NSString *, NSMutableArray<NSDictionary *> *> *layoutGroups = [NSMutableDictionary new];
    NSMapTable *descriptors = [NSMapTable strongToStrongObjectsMapTable];
    NSUInteger controlCount = 0;
    for(PGElementNode *node in flat)
    {
        if([decorationOwners objectForKey:node] != nil || !node.visible || node.rect.width <= 0 || node.rect.height <= 0 ||
           !(node.clickable || node.interactive || PGPlanningValued(node))) continue;
        PGElementNode *cell = [owners objectForKey:node];
        // Row labels and cell IDs describe the item, not a newly discovered page.
        // Outside rows both IDs and labels anchor distinct semantic controls.
        NSString *base = PGPlanningDigest(@[node.type ?: @"", node == cell ? @"" : (node.identifier ?: @""),
            node.controller ?: @"", cell ? @[] : PGExplorationLabelIdentity(node, flat, pageAnchors.count >= 2)]);
        BOOL syntheticVisual = [node.rawType isEqualToString:@"VisualIcon"] ||
            [node.identifier hasPrefix:@"visual-icon:"] ||
            [node.type isEqualToString:@"ocr-button"];
        NSMutableDictionary *descriptor = [@{@"base": base, @"rect": PGPlanningRect(node),
            // Ranking is deliberately independent of page-anchor/badge rules.
            // Reused IDs do not prove target identity, but are insufficient
            // evidence to call a control newly observed merely for its label.
            @"scheduling_base": PGPlanningDigest(@[node.type ?: @"",node.controller ?: @"",
                node.identifier.length ? @[@"identified",node.identifier] : @[@"literal",node.label ?: @""]]),
            @"anonymous": @(node.identifier.length == 0 && node.label.length == 0),
            @"named_layout": @(!syntheticVisual && (node.identifier.length > 0 || node.label.length > 0) && cell == nil && !PGPlanningValued(node)),
            @"row": cell ? [rowKeys objectForKey:cell] : @""} mutableCopy];
        if(groups[base] == nil) groups[base] = [NSMutableArray new];
        [groups[base] addObject:descriptor];
        // A native control's drawing may animate beyond its own frame. That
        // weak ancestry affects page topology only: all original descriptors
        // remain below for separate immutable target anchors and action IDs.
        if([PGNodeOwnership controlOwningLayoutImage:node inNodes:rawFlat] == nil)
        {
            if(layoutGroups[base] == nil) layoutGroups[base] = [NSMutableArray new];
            [layoutGroups[base] addObject:descriptor];
        }
        [descriptors setObject:descriptor forKey:node];
        controlCount++;
    }
    if(controlCount == 0) return nil;
    NSMutableDictionary *snapshots = [NSMutableDictionary new];
    for(NSString *base in groups)
    {
        NSMutableArray *group = groups[base];
        BOOL geometric = group.count > 1 || [group[0][@"anonymous"] boolValue];
        [group sortUsingComparator:^NSComparisonResult(id a, id b) { return PGPlanningCompareRects(a, b); }];
        NSMutableArray *snapshot = [NSMutableArray new];
        for(NSMutableDictionary *descriptor in group)
        {
            descriptor[@"geometric"] = @(geometric);
            [snapshot addObject:@{@"rect": descriptor[@"rect"], @"geometric": @(geometric), @"named_layout": descriptor[@"named_layout"]}];
        }
        snapshots[base] = [snapshot copy];
    }
    NSMutableArray *shape = [NSMutableArray new];
    NSMutableDictionary *layoutSnapshots = [NSMutableDictionary new];
    NSUInteger layoutCount = 0;
    for(NSString *base in layoutGroups)
    {
        NSMutableArray *group = layoutGroups[base];
        BOOL geometric = group.count > 1 || [group[0][@"anonymous"] boolValue];
        [group sortUsingComparator:^NSComparisonResult(id a, id b) { return PGPlanningCompareRects(a, b); }];
        NSMutableArray *snapshot = [NSMutableArray new];
        for(NSDictionary *descriptor in group)
        {
            [shape addObject:PGPlanningDigest(@[base, geometric ? descriptor[@"rect"] : @[]])];
            [snapshot addObject:@{@"rect":descriptor[@"rect"], @"geometric":@(geometric), @"named_layout":descriptor[@"named_layout"]}];
        }
        layoutSnapshots[base] = snapshot;
        layoutCount += group.count;
    }
    if(layoutCount == 0) return nil;
    NSString *exact = PGPlanningDigest(@[activity, [shape sortedArrayUsingSelector:@selector(compare:)]]);
    PGPlanningFamily *chosen = nil;
    NSUInteger matches = 0;
    for(PGPlanningFamily *anchor in _anchors)
    {
        if(![anchor.activity isEqual:activity]) continue;
        if([anchor.exact isEqual:exact]) { chosen = anchor; matches = 1; break; }
        if(PGPlanningMatches(anchor, layoutSnapshots, layoutCount)) { chosen = anchor; matches++; }
    }
    // A frame between two retained anchors is unknown, not a fresh family that
    // could renew attempted actions or turn geometric uncertainty into novelty.
    if(matches > 1) return nil;
    if(matches == 0)
    {
        chosen = [PGPlanningFamily new];
        chosen.activity = activity; chosen.exact = exact; chosen.page = exact;
        chosen.groups = layoutSnapshots; chosen.count = layoutCount;
        chosen.targetGroups = [NSMutableDictionary new];
        if(_anchors.count >= PGPlanningFamilyLimit) [_anchors removeObjectAtIndex:0];
    }
    else [_anchors removeObjectIdenticalTo:chosen];
    [_anchors addObject:chosen];

    // First-seen target geometry for an optional affordance absent from the
    // original topology. Groups are never extended or moved; storage is bounded.
    for(NSString *base in [snapshots.allKeys sortedArrayUsingSelector:@selector(compare:)])
    {
        NSArray *group = snapshots[base];
        if(chosen.targetGroups[base] == nil && chosen.targetCount + group.count <= PGPlanningTargetLimit)
        { chosen.targetGroups[base] = group; chosen.targetCount += group.count; }
    }
    NSMapTable *targetKeys = [NSMapTable strongToStrongObjectsMapTable];
    NSMutableSet *uncertainLayoutGroups = [NSMutableSet new];
    for(NSString *base in snapshots)
    {
        NSArray *old = chosen.targetGroups[base], *current = snapshots[base];
        if(old.count < 2 || old.count != current.count) continue;
        BOOL namedLayout = YES, aligned = YES;
        for(NSUInteger i = 0; i < old.count; i++)
        {
            if(![old[i][@"named_layout"] boolValue] || ![current[i][@"named_layout"] boolValue]) namedLayout = NO;
            if(!PGPlanningNear(old[i][@"rect"], current[i][@"rect"])) aligned = NO;
        }
        // A partly shifted group may coincide with its own neighbor's anchor.
        // Page support from OTHER groups does not establish those occurrences.
        if(namedLayout && !aligned) [uncertainLayoutGroups addObject:base];
    }
    NSMutableArray *values = [NSMutableArray new], *contextValues = [NSMutableArray new];
    NSMutableDictionary *valueFragments=[NSMutableDictionary new];
    BOOL known = YES, contextKnown = YES;
    BOOL hasFormAnchor = NO;
    NSUInteger nonValuedInteractiveCount = 0;
    for(PGElementNode *node in flat)
    {
        if(!PGPlanningSemanticNode(node)) continue;
        NSString *t = node.type.lowercaseString ?: @"";
        if(PGPlanningInput(node) || [t containsString:@"stepper"] || [t containsString:@"picker"])
        {
            hasFormAnchor = YES;
        }
        else if(!PGPlanningValued(node) && (node.clickable || node.interactive))
        {
            nonValuedInteractiveCount += 1;
        }
    }
    BOOL denseNonFormPage = !hasFormAnchor && nonValuedInteractiveCount >= 3;
    for(PGElementNode *node in flat)
    {
        NSDictionary *descriptor = [descriptors objectForKey:node];
        if(descriptor == nil) continue;
        NSArray *old = chosen.targetGroups[descriptor[@"base"]], *current = groups[descriptor[@"base"]];
        NSDictionary *anchor = nil;
        if(old.count == 1 && current.count == 1 && ![old[0][@"geometric"] boolValue] && ![descriptor[@"geometric"] boolValue])
            anchor = old[0];
        else
        {
            NSUInteger forward = 0, reverse = 0, local = 0;
            for(NSDictionary *candidate in old)
                if(PGPlanningNear(candidate[@"rect"], descriptor[@"rect"])) { forward++; anchor = candidate; }
            if(forward == 1)
                for(NSDictionary *other in current)
                {
                    if(PGPlanningNear(other[@"rect"], anchor[@"rect"])) reverse++;
                    if(PGPlanningNear(other[@"rect"], descriptor[@"rect"])) local++;
                }
            if(forward != 1 || reverse != 1 || local != 1) anchor = nil;
        }
        if([ambiguousRows containsObject:node] || [uncertainLayoutGroups containsObject:descriptor[@"base"]]) anchor = nil;
        NSString *target = anchor ? PGPlanningDigest(@[chosen.page, descriptor[@"base"], descriptor[@"row"],
            [anchor[@"geometric"] boolValue] ? anchor[@"rect"] : @[]]) : nil;
        if(target) [targetKeys setObject:target forKey:node];
        if(PGPlanningValued(node))
        {
            if(node.value == nil || target == nil) known = NO;
            NSString *fragment=PGPlanningDigest(@[target ?: descriptor[@"base"], node.value ?: (id)NSNull.null]);
            [values addObject:fragment];
            if(target) valueFragments[target]=fragment;
            if(PGPlanningFormContextValued(node, hasFormAnchor, denseNonFormPage, PGPlanningInRow(node, flat)))
            {
                if(node.value == nil || target == nil) contextKnown = NO;
                [contextValues addObject:fragment];
            }
        }
    }
    PGExplorationState *state = [PGExplorationState new];
    state.pageKey = chosen.page; state.activity = activity;
    state.contentKey = PGPlanningDigest([content sortedArrayUsingSelector:@selector(compare:)]);
    state.valueKey = PGPlanningDigest([values sortedArrayUsingSelector:@selector(compare:)]);
    state.valuesKnown = known;
    state.valueFragments=[valueFragments copy];
    if(known) chosen.lastKnownValueKey = state.valueKey;
    if(contextKnown) chosen.lastKnownContextValueKey = PGPlanningDigest([contextValues sortedArrayUsingSelector:@selector(compare:)]);
    state.actionKeys = [NSMapTable strongToStrongObjectsMapTable];
    state.probeKeys = targetKeys;
    for(PGElementNode *node in flat)
    {
        NSString *target = [targetKeys objectForKey:node];
        if(target == nil) continue;
        // TYPE, Stepper, and Picker must not create their own next frontier action.
        // Unknown form values retain the last known control identity instead of rearming controls.
        NSString *context = PGPlanningSelfValueMuted(node) ? @"" : (chosen.lastKnownContextValueKey ?: @"");
        [state.actionKeys setObject:PGPlanningDigest(@[target, context]) forKey:node];
    }
    // Keep source nodes and their own geometry. Sharing an existing action key
    // only avoids re-exploring the same control through a redundant image layer.
    for(PGElementNode *node in flat)
    {
        PGElementNode *owner = [decorationOwners objectForKey:node];
        NSString *key = owner ? [state.actionKeys objectForKey:owner] : nil;
        if(key) [state.actionKeys setObject:key forKey:node];
        NSString *probe = owner ? [state.probeKeys objectForKey:owner] : nil;
        if(probe) [state.probeKeys setObject:probe forKey:node];
    }
    // Do not carry source nodes/locators across observations or infer that
    // inherited controls are covered. This bounded contrast affects ranking
    // only; ambiguous, anonymous and row-owned targets remain ordinary choices.
    NSMutableDictionary<NSString *,NSNumber *> *schedulingCounts=[NSMutableDictionary new];
    for(PGElementNode *node in flat)
    {
        NSString *base=[descriptors objectForKey:node][@"scheduling_base"];
        if(base) schedulingCounts[base]=@([schedulingCounts[base] unsignedIntegerValue]+1);
    }
    if(schedulingCounts.count<=PGPlanningTargetLimit)
    {
        PGExplorationContrast *contrast=[PGExplorationContrast new];contrast.activity=activity;
        contrast.bases=[NSSet setWithArray:schedulingCounts.allKeys];state.schedulingContrast=contrast;
        NSMutableDictionary *actions=[NSMutableDictionary new];
        for(PGElementNode *node in flat)
        {
            NSDictionary *d=[descriptors objectForKey:node];NSString *key=[state actionKeyForNode:node];
            if(key && d && [schedulingCounts[d[@"scheduling_base"]] unsignedIntegerValue]==1 &&
               ![d[@"anonymous"] boolValue] && [d[@"row"] length]==0)
                actions[key]=d[@"scheduling_base"];
        }
        state.schedulingActions=actions;
    }
    NSMutableDictionary *regions=[NSMutableDictionary new];
    if(activity.length && flat.count<=PGPlanningTargetLimit)
        for(PGElementNode *node in flat)
        {
            NSDictionary *d=[descriptors objectForKey:node];NSString *action=[state actionKeyForNode:node];
            if(!action || !d || [d[@"anonymous"] boolValue] || [d[@"row"] length] || !PGPlanningSemanticNode(node) ||
               ![@[@"Button",@"ToolbarButton",@"MenuItem",@"Link",@"Image",@"Icon",@"ocr-button"] containsObject:node.type]) continue;
            NSUInteger matches=0;
            // Use the complete current tree, not just selector eligibility.
            // A coincident/near duplicate never earns a region correspondence.
            for(PGElementNode *other in rawFlat)
                if(other.visible && [other.type isEqual:node.type] && [other.controller isEqual:node.controller] &&
                   PGPlanningRegionNear(node.rect,other.rect)) matches++;
            if(matches==1) regions[action]=@{@"activity":activity,@"type":node.type,@"controller":node.controller ?: @"",@"rect":PGPlanningRect(node)};
        }
    state.pointRegions=regions;
    return state;
}
@end
