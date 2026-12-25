#import "PGTargetReadiness.h"
#import "PGActionFilter.h"
#import "PGActionSafety.h"
#import <CoreGraphics/CoreGraphics.h>
#import <float.h>
#import <math.h>

static const NSUInteger PGTargetObservationLimit = 3;
static const NSTimeInterval PGTargetWaitLimit = 3.0;

static NSString *PGTargetDiagnosticText(NSString *text, NSUInteger limit)
{
    if(text.length <= limit) return text ?: @"";
    // Do not split a UTF-16 surrogate pair in a bounded JSON field.
    unichar last = [text characterAtIndex:limit - 1];
    if(last >= 0xd800 && last <= 0xdbff) limit--;
    return [text substringToIndex:limit];
}

static NSDictionary *PGTargetDiagnosticNode(PGElementNode *node)
{
    return @{@"type": PGTargetDiagnosticText(node.type, 64),
             @"label": PGTargetDiagnosticText(node.label, 128),
             @"identifier": PGTargetDiagnosticText(node.identifier, 128),
             @"rect": @[@(node.rect.left), @(node.rect.top), @(node.rect.width), @(node.rect.height)]};
}

static BOOL PGTargetSameRect(PGElementRect a, PGElementRect b, NSInteger tolerance)
{
    return labs(a.left - b.left) <= tolerance && labs(a.top - b.top) <= tolerance &&
           labs(a.width - b.width) <= tolerance && labs(a.height - b.height) <= tolerance;
}

static BOOL PGTargetOverlaps(PGElementRect a, PGElementRect b)
{
    if(a.width <= 0 || a.height <= 0 || b.width <= 0 || b.height <= 0) return NO;
    CGRect first = CGRectMake(a.left, a.top, a.width, a.height);
    CGRect second = CGRectMake(b.left, b.top, b.width, b.height);
    CGRect overlap = CGRectIntersection(first, second);
    if(CGRectIsNull(overlap) || CGRectIsEmpty(overlap)) return NO;
    double intersection = overlap.size.width * overlap.size.height;
    double unionArea = a.width * (double)a.height + b.width * (double)b.height - intersection;
    return unionArea > 0 && intersection / unionArea >= 0.7;
}

static BOOL PGTargetOwnsDecoration(PGElementNode *target, PGElementNode *other, NSArray<PGElementNode *> *flat)
{
    if(![@[@"Button", @"Switch", @"Link", @"ToolbarButton", @"MenuItem"] containsObject:target.type] ||
       ![@[@"Image", @"Icon"] containsObject:other.type] ||
       ![target.ownership isKindOfClass:PGNodeOwnership.class] ||
       ![other.ownership isKindOfClass:PGNodeOwnership.class] ||
       ![other.ownership isOwnedBy:target.ownership]) return NO;
    PGElementNode *owner = nil;
    for(PGElementNode *candidate in flat)
    {
        if(![candidate.ownership isKindOfClass:PGNodeOwnership.class] ||
           ![other.ownership isOwnedBy:candidate.ownership]) continue;
        if(owner != nil) return NO;
        owner = candidate;
    }
    return owner == target;
}

// Frame-local raw ancestry only. Count hidden/disabled duplicates too; neither
// visibility nor eligibility can turn an ambiguous raw path into a unique one.
@interface PGTargetRowAncestry : NSObject
- (instancetype)initWithNodes:(NSArray<PGElementNode *> *)nodes;
- (PGNodeOwnership *)uniqueOwnershipForNode:(PGElementNode *)node;
@end
@implementation PGTargetRowAncestry
{
    NSMapTable<PGElementNode *, PGNodeOwnership *> *_ownerships;
    NSCountedSet<NSArray *> *_paths;
}
- (instancetype)initWithNodes:(NSArray<PGElementNode *> *)nodes
{
    self=[super init];if(self)
    {
        _ownerships=[NSMapTable strongToStrongObjectsMapTable];_paths=[NSCountedSet new];
        for(PGElementNode *node in nodes)
        {
            if(![node.ownership isKindOfClass:PGNodeOwnership.class]) continue;
            PGNodeOwnership *value=[PGNodeOwnership ownershipFromFields:node.ownership.fields];
            if(value==nil) continue;
            [_ownerships setObject:value forKey:node];
            [_paths addObject:@[value.fields[@"generation"],value.fields[@"path"]]];
        }
    }
    return self;
}
- (PGNodeOwnership *)uniqueOwnershipForNode:(PGElementNode *)node
{
    PGNodeOwnership *value=[_ownerships objectForKey:node];
    return value && [_paths countForObject:@[value.fields[@"generation"],value.fields[@"path"]]]==1 ? value : nil;
}
@end

static BOOL PGTargetRowDescendant(PGNodeOwnership *node,PGNodeOwnership *row)
{
    return node!=nil && row!=nil && [node.fields[@"generation"] isEqual:row.fields[@"generation"]] &&
        [node.fields[@"path"] hasPrefix:[row.fields[@"path"] stringByAppendingString:@"/"]];
}

@implementation PGTargetReadiness
{
    PGOperate *_pendingOperate;
    NSString *_activity;
    NSString *_identifier;
    NSString *_label;
    NSString *_type;
    NSString *_rowContext;
    PGElementRect _origin;
    PGElementRect _previous;
    BOOL _hasPrevious;
    NSTimeInterval _started;
    NSUInteger _observations;
    NSArray<PGElementNode *> *_previewNodes;
    NSArray<PGElementNode *> *_previewFlatNodes;
    NSArray<PGElementNode *> *_previewCells;
    NSArray<PGElementNode *> *_previewNonDecoratedLabeledNodes;
    NSMapTable<PGElementNode *, NSNumber *> *_previewUsability;
    NSDictionary *_cancellationEvidence;
    PGTargetRowAncestry *_previewRowAncestry;
    NSDictionary *_sourceRowEvidence;
    NSUInteger _observedScopedRows, _observedExcludedLabels;
}

- (PGOperate *)pendingOperate { return _pendingOperate; }

+ (BOOL)supportsOperate:(PGOperate *)operate
{
    return [@[@"CLICK", @"DOUBLE_TAP", @"LONG_PRESS"] containsObject:operate.act.uppercaseString ?: @""];
}

+ (NSArray<NSNumber *> *)interiorOffsetForTarget:(PGElementNode *)target frame:(CGRect)frame nodes:(NSArray<PGElementNode *> *)nodes
{
    return [self interiorOffsetForTarget:target frame:frame flatNodes:[PGElementNode flattenedNodes:nodes]];
}

+ (NSArray<NSNumber *> *)interiorOffsetForTarget:(PGElementNode *)target frame:(CGRect)frame flatNodes:(NSArray<PGElementNode *> *)flat
{
    BOOL isCell = [target.type isEqual:@"Cell"];
    if((![target.type isEqual:@"Button"] && !isCell) || (target.identifier.length == 0 && target.label.length == 0) ||
       target.geometry != nil || target.hitTest != nil ||
       ![PGActionFilter includeNode:target kind:PGActionFilterEnabled visits:0] ||
       !isfinite(frame.origin.x) || !isfinite(frame.origin.y) || !isfinite(frame.size.width) ||
       !isfinite(frame.size.height) || frame.size.width < 16 || frame.size.height < 16) return nil;
    NSUInteger identities = 0;
    for(PGElementNode *node in flat)
    {
        if(![node.type isEqual:target.type] || ![(node.label ?: @"") isEqual:target.label ?: @""]) continue;
        if(target.identifier.length > 0 ? [node.identifier isEqual:target.identifier] : PGTargetOverlaps(node.rect, target.rect))
            identities++;
    }
    if(identities != 1) return nil; // Hidden/disabled duplicates remain evidence.
    NSMutableArray<NSValue *> *covers = [NSMutableArray array];
    BOOL centerCovered = NO;
    CGPoint center = CGPointMake(CGRectGetMidX(frame), CGRectGetMidY(frame));
    for(PGElementNode *other in flat)
    {
        if(other == target || other.rect.width <= 0 || other.rect.height <= 0) continue;
        CGRect cover = CGRectMake(other.rect.left, other.rect.top, other.rect.width, other.rect.height);
        CGRect overlap = CGRectIntersection(frame, cover);
        if(CGRectIsNull(overlap) || CGRectIsEmpty(overlap)) continue;
        // Even an unchosen side point must not route around a purchase,
        // destructive, disabled, unknown panel or otherwise excluded control.
        if([PGActionSafety nodeIsDestructive:other]) return nil;
        if(!other.visible || !(other.clickable || other.interactive)) continue;
        if(PGTargetOwnsDecoration(target, other, flat))
        {
            NSUInteger copies = 0;
            for(PGElementNode *node in flat)
                if([node.ownership.fields[@"generation"] isEqual:other.ownership.fields[@"generation"]] &&
                   [node.ownership.fields[@"path"] isEqual:other.ownership.fields[@"path"]]) copies++;
            if(copies != 1) return nil;
            continue;
        }
        if(isCell)
        {
            // A Cell may enclose decorative images/icons or subordinate buttons;
            // avoid all child controls (and still reject disabled/purchase/outer covers).
            if(![PGActionFilter includeNode:other kind:PGActionFilterEnabled visits:0]) return nil;
            if(CGRectContainsRect(cover, frame)) return nil;
            if(!CGRectContainsRect(frame, cover) && ![other.type isEqual:@"Button"]) return nil;
            centerCovered |= CGRectContainsPoint(cover, center);
            [covers addObject:[NSValue valueWithBytes:&cover objCType:@encode(CGRect)]];
            continue;
        }
        if(![other.type isEqual:@"Button"] ||
           other.geometry != nil || other.hitTest != nil ||
           ![PGActionFilter includeNode:other kind:PGActionFilterEnabled visits:0]) return nil;
        // Only partial edge overlap between peer controls. A control floating
        // inside another control is unresolved layering, not a free-side hint.
        if(CGRectContainsRect(cover, frame) || CGRectContainsRect(frame, cover)) return nil;
        centerCovered |= CGRectContainsPoint(cover, center);
        [covers addObject:[NSValue valueWithBytes:&cover objCType:@encode(CGRect)]];
    }
    if(!centerCovered) return nil; // Preserve ordinary center execution.
    const CGPoint offsets[] = {{.25,.5},{.75,.5},{.5,.25},{.5,.75},
                               {.25,.25},{.75,.25},{.25,.75},{.75,.75}};
    for(NSUInteger index = 0; index < sizeof(offsets) / sizeof(offsets[0]); index++)
    {
        CGPoint offset = offsets[index];
        CGPoint point = CGPointMake(frame.origin.x + frame.size.width * offset.x,
                                    frame.origin.y + frame.size.height * offset.y);
        if(!CGRectContainsPoint(CGRectInset(frame, 4, 4), point)) continue;
        BOOL clear = YES;
        for(NSValue *value in covers)
        {
            CGRect cover; [value getValue:&cover size:sizeof(cover)];
            if(CGRectContainsPoint(CGRectInset(cover, -4, -4), point)) { clear = NO; break; }
        }
        if(clear && [PGActionSafety denialForInjectionPoint:point nodes:flat] == nil)
            return @[@(offset.x), @(offset.y)];
    }
    return nil;
}

- (NSString *)preparationRejectionForNode:(PGElementNode *)node nodes:(NSArray<PGElementNode *> *)nodes activity:(NSString *)activity
{
    return [self preparationRejectionDetailsForNode:node nodes:nodes activity:activity][@"reason"];
}

- (NSDictionary *)preparationRejectionDetailsForNode:(PGElementNode *)node nodes:(NSArray<PGElementNode *> *)nodes activity:(NSString *)activity
{
    if(_previewNodes != nodes)
    {
        _previewNodes = nodes;
        _previewFlatNodes = [PGElementNode flattenedNodes:nodes];
        NSMutableArray<PGElementNode *> *cells = [NSMutableArray array];
        NSMutableArray<PGElementNode *> *labeled = [NSMutableArray array];
        for(PGElementNode *item in _previewFlatNodes)
        {
            if(!item.visible) continue;
            if([item.type.lowercaseString containsString:@"cell"]) [cells addObject:item];
            if(item.label.length > 0 && [PGNodeOwnership controlOwningRedundantDecoration:item inNodes:_previewFlatNodes] == nil)
            {
                [labeled addObject:item];
            }
        }
        _previewCells = cells;
        _previewNonDecoratedLabeledNodes = labeled;
        _previewUsability = [NSMapTable strongToStrongObjectsMapTable];
        _previewRowAncestry = nil;
    }
    PGTargetReadiness *preview = [PGTargetReadiness new];
    preview->_previewFlatNodes = _previewFlatNodes;
    preview->_previewCells = _previewCells;
    preview->_previewNonDecoratedLabeledNodes = _previewNonDecoratedLabeledNodes;
    preview->_previewUsability = _previewUsability;
    preview->_previewRowAncestry = _previewRowAncestry;
    __block NSDictionary *details = nil;
    preview.eventHandler = ^(NSDictionary *fields) {
        if([fields[@"phase"] isEqual:@"cancelled"])
        {
            NSMutableDictionary *row = [fields mutableCopy];
            if(row[@"candidate"] == nil) row[@"candidate"] = PGTargetDiagnosticNode(node);
            details = [row copy];
        }
    };
    // Do not add query hints that the real, freshly selected CLICK lacks.
    PGOperate *operate = [PGOperate clickOnNode:node];
    [preview prepareOperate:operate sourceNodes:nodes observedNodes:nodes activity:activity readable:YES now:0];
    _previewRowAncestry = preview->_previewRowAncestry;
    return details;
}

- (BOOL)usable:(PGElementNode *)node
{
    NSNumber *cached = [_previewUsability objectForKey:node];
    if(cached != nil) return cached.boolValue;
    BOOL usable = node.rect.width > 0 && node.rect.height > 0 &&
           [PGActionFilter includeNode:node kind:PGActionFilterEnabled visits:0];
    [_previewUsability setObject:@(usable) forKey:node];
    return usable;
}

- (NSString *)rowContextForNode:(PGElementNode *)target nodes:(NSArray<PGElementNode *> *)nodes evidence:(NSDictionary **)evidence
{
    *evidence=@{@"basis":@"none",@"excluded_labels":@0};
    // Public snapshots can be flat. The smallest Cell containing the complete
    // target provides the same context for flat snapshots and nested stub trees.
    CGRect frame = CGRectMake(target.rect.left, target.rect.top, target.rect.width, target.rect.height);
    PGElementNode *owner = nil;
    double smallest = DBL_MAX;
    BOOL ambiguous = NO;
    BOOL usePreviewCells = (_previewFlatNodes == nodes && _previewCells != nil);
    NSArray<PGElementNode *> *cellCandidates = usePreviewCells ? _previewCells : nodes;
    for(PGElementNode *node in cellCandidates)
    {
        if(!usePreviewCells && (!node.visible || ![node.type.lowercaseString containsString:@"cell"])) continue;
        CGRect rect = CGRectMake(node.rect.left, node.rect.top, node.rect.width, node.rect.height);
        if(CGRectIsEmpty(rect) || !CGRectContainsRect(rect, frame)) continue;
        double area = node.rect.width * (double)node.rect.height;
        if(area < smallest) { owner = node; smallest = area; ambiguous = NO; }
        else if(area == smallest && node != owner) ambiguous = YES;
    }
    if(ambiguous) {*evidence=@{@"basis":@"ambiguous_geometric_row",@"excluded_labels":@0};return @"#ambiguous";}
    if(owner == nil) return @"";
    CGRect row = CGRectMake(owner.rect.left, owner.rect.top, owner.rect.width, owner.rect.height);
    NSMutableArray<PGElementNode *> *labelNodes = [NSMutableArray array];
    if(_previewFlatNodes == nodes && _previewNonDecoratedLabeledNodes != nil)
    {
        for(PGElementNode *node in _previewNonDecoratedLabeledNodes)
        {
            CGRect rect = CGRectMake(node.rect.left, node.rect.top, node.rect.width, node.rect.height);
            if(!CGRectIsEmpty(rect) && CGRectContainsRect(row, rect)) [labelNodes addObject:node];
        }
    }
    else
    {
        for(PGElementNode *node in nodes)
        {
            if(!node.visible || node.label.length == 0 ||
               [PGNodeOwnership controlOwningRedundantDecoration:node inNodes:nodes] != nil) continue;
            CGRect rect = CGRectMake(node.rect.left, node.rect.top, node.rect.width, node.rect.height);
            if(!CGRectIsEmpty(rect) && CGRectContainsRect(row, rect)) [labelNodes addObject:node];
        }
    }
    BOOL usePreviewAncestry = (_previewFlatNodes == nodes && _previewRowAncestry != nil);
    PGTargetRowAncestry *ancestry = usePreviewAncestry ? _previewRowAncestry : [[PGTargetRowAncestry alloc] initWithNodes:nodes];
    // Only isolated previews share the immutable index, always within the
    // current admitted observation. Real preparation rebuilds for each frame.
    if(_previewUsability != nil && _previewFlatNodes == nodes) _previewRowAncestry = ancestry;
    PGNodeOwnership *ownerPath=[ancestry uniqueOwnershipForNode:owner];
    BOOL scoped=PGTargetRowDescendant([ancestry uniqueOwnershipForNode:target],ownerPath);
    BOOL ownSemantics=owner.label.length>0 || owner.identifier.length>0;
    if(scoped && !ownSemantics)
        for(PGElementNode *node in labelNodes)
            if(node!=target && PGTargetRowDescendant([ancestry uniqueOwnershipForNode:node],ownerPath))
            {ownSemantics=YES;break;}
    // A generic child alone cannot replace a row identity supplied only by
    // an external title. Keep the old geometric context in that case.
    scoped=scoped && ownSemantics;
    // Validate the complete geometric context before excluding any label.
    // An uncertain internal label cannot justify dropping a known external
    // title: missing, mixed-generation or duplicate paths keep the whole row
    // on the original conservative geometric comparison.
    if(scoped)
        for(PGElementNode *node in labelNodes)
        {
            PGNodeOwnership *path=[ancestry uniqueOwnershipForNode:node];
            if(path==nil || ![path.fields[@"generation"] isEqual:ownerPath.fields[@"generation"]])
            {scoped=NO;break;}
        }
    NSUInteger excluded=0;NSMutableArray<NSString *> *labels=[NSMutableArray array];
    for(PGElementNode *node in labelNodes)
    {
        PGNodeOwnership *path=[ancestry uniqueOwnershipForNode:node];
        BOOL knownOutside=scoped && path!=nil && [path.fields[@"generation"] isEqual:ownerPath.fields[@"generation"]] &&
            ![path.fields[@"path"] isEqual:ownerPath.fields[@"path"]] && !PGTargetRowDescendant(path,ownerPath);
        if(knownOutside) {excluded++;continue;}
        [labels addObject:node.label];
    }
    *evidence=@{@"basis":scoped?@"same_observation_ancestry":@"geometric_fallback",@"excluded_labels":@(excluded)};
    NSData *data = [NSJSONSerialization dataWithJSONObject:@[owner.identifier ?: @"", [labels sortedArrayUsingSelector:@selector(compare:)]] options:0 error:NULL];
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"#ambiguous";
}

- (void)emit:(NSString *)phase reason:(NSString *)reason now:(NSTimeInterval)now
{
    if(self.eventHandler == nil) return;
    NSMutableDictionary *fields = [@{@"phase": phase, @"reason": reason ?: @"",
                        @"observations": @(_observations),
                        @"duration_ms": @((NSInteger)(MAX(0, now - _started) * 1000))} mutableCopy];
    if([phase isEqual:@"cancelled"] && [reason isEqual:@"target_covered"] && _cancellationEvidence != nil)
        [fields addEntriesFromDictionary:_cancellationEvidence];
    if(_pendingOperate.preparedTapOffset != nil)
        fields[@"interior_offset"] = _pendingOperate.preparedTapOffset;
    if(_sourceRowEvidence!=nil && ![_sourceRowEvidence[@"basis"] isEqual:@"none"])
        fields[@"row_context"]=@{@"source_basis":_sourceRowEvidence[@"basis"],
            @"action_id":_pendingOperate.actionID ?: @"",
            @"source_excluded_labels":_sourceRowEvidence[@"excluded_labels"],
            @"observed_scoped_candidates":@(_observedScopedRows),@"observed_excluded_labels":@(_observedExcludedLabels)};
    self.eventHandler([fields copy]);
}

- (PGTargetReadinessStatus)cancel:(NSString *)reason now:(NSTimeInterval)now
{
    [self emit:@"cancelled" reason:reason now:now];
    _cancellationEvidence = nil;
    _pendingOperate.preparedTapOffset = nil;
    _pendingOperate = nil;
    _hasPrevious = NO;
    return PGTargetReadinessCancelled;
}

- (PGTargetReadinessStatus)prepareOperate:(PGOperate *)operate
                             sourceNodes:(NSArray<PGElementNode *> *)sourceNodes
                           observedNodes:(NSArray<PGElementNode *> *)observedNodes
                                activity:(NSString *)activity
                                readable:(BOOL)readable
                                     now:(NSTimeInterval)now
{
    _observedScopedRows=0;_observedExcludedLabels=0;
    NSArray<PGElementNode *> *source = nil;
    if(_pendingOperate == nil)
    {
        _sourceRowEvidence=nil;
        _cancellationEvidence = nil;
        _started = now;
        _observations = 0;
        _hasPrevious = NO;
        operate.exactTarget = NO;
        operate.preparedTapOffset = nil;
        if(![PGTargetReadiness supportsOperate:operate]) return [self cancel:@"unsupported" now:now];
        source = (_previewFlatNodes != nil && sourceNodes == observedNodes) ? _previewFlatNodes : [PGElementNode flattenedNodes:sourceNodes];
        NSMutableArray<PGElementNode *> *seeds = [NSMutableArray array];
        for(PGElementNode *node in source)
        {
            if(![self usable:node]) continue;
            BOOL match = operate.queryIdentifier.length > 0 ? [node.identifier isEqual:operate.queryIdentifier] :
                         PGTargetSameRect(node.rect, operate.rect, 0);
            if(match && (operate.queryText.length == 0 || [node.label isEqual:operate.queryText])) [seeds addObject:node];
        }
        if(seeds.count > 1 && operate.queryText.length == 0 && operate.text.length > 0)
        {
            NSMutableArray<PGElementNode *> *byText = [NSMutableArray array];
            for(PGElementNode *seed in seeds)
            {
                if([seed.label isEqual:operate.text]) [byText addObject:seed];
            }
            if(byText.count == 1) seeds = byText;
        }
        if(seeds.count > 1 && operate.name.length > 0)
        {
            NSMutableArray<PGElementNode *> *targets = [NSMutableArray array];
            for(PGElementNode *seed in seeds)
            {
                BOOL decoration = NO;
                for(PGElementNode *candidate in seeds)
                    if([candidate.type isEqual:operate.name] && PGTargetOwnsDecoration(candidate, seed, source))
                    { decoration = YES; break; }
                // Type alone never discards a seed. Same-rect independent
                // siblings retain ambiguity, including anonymous Buttons.
                if(!decoration) [targets addObject:seed];
            }
            seeds = targets;
        }
        if(seeds.count != 1) return [self cancel:seeds.count > 1 ? @"ambiguous_source" : @"source_missing" now:now];
        PGElementNode *seed = seeds.firstObject;
        _identifier = seed.identifier ?: @"";
        _label = seed.label ?: @"";
        _type = seed.type ?: @"";
        NSDictionary *sourceRowEvidence=nil;
        _rowContext = [self rowContextForNode:seed nodes:source evidence:&sourceRowEvidence];
        _sourceRowEvidence=sourceRowEvidence;
        if([_rowContext isEqual:@"#ambiguous"]) return [self cancel:@"ambiguous_row" now:now];
        _origin = seed.rect;
        _activity = activity ?: @"";
        _pendingOperate = operate;
    }
    else if(operate != _pendingOperate)
    {
        return [self cancel:@"plan_replaced" now:now];
    }
    if(![_activity isEqual:activity ?: @""]) return [self cancel:@"page_changed" now:now];
    if(!readable || observedNodes.count == 0) return [self cancel:@"unreadable" now:now];
    if(now - _started >= PGTargetWaitLimit || now < _started) return [self cancel:@"wait_budget" now:now];
    _observations++;
    NSMutableArray<PGElementNode *> *matches = [NSMutableArray array];
    NSArray<PGElementNode *> *flat = (observedNodes == sourceNodes && source != nil)
        ? source
        : [PGElementNode flattenedNodes:observedNodes];
    BOOL changedRow = NO;
    for(PGElementNode *node in flat)
    {
        if(![self usable:node] || ![node.type isEqual:_type]) continue;
        if(_identifier.length > 0 && ![node.identifier isEqual:_identifier]) continue;
        // A reused unique ID does not authorize different business content.
        // Empty -> named changes intent too; value-only changes are not labels.
        if(![(node.label ?: @"") isEqual:_label]) continue;
        if(_identifier.length == 0 && _label.length == 0 &&
           (node.identifier.length > 0 || node.label.length > 0 || !PGTargetOverlaps(_origin, node.rect))) continue;
        NSDictionary *rowEvidence=nil;NSString *context = [self rowContextForNode:node nodes:flat evidence:&rowEvidence];
        if([rowEvidence[@"basis"] isEqual:@"same_observation_ancestry"]) _observedScopedRows++;
        _observedExcludedLabels+=[rowEvidence[@"excluded_labels"] unsignedIntegerValue];
        if(![_rowContext isEqual:context]) { changedRow = YES; continue; }
        [matches addObject:node];
    }
    BOOL spatialLabel = NO;
    BOOL clearCenter = NO;
    NSArray<NSNumber *> *interiorOffset = nil;
    if(matches.count > 1 &&
       ((_identifier.length == 0 && _label.length > 0 && [_type isEqual:@"Button"]) ||
        (_identifier.length > 0 && _rowContext.length > 0 && ([_type isEqual:@"Button"] || [_type isEqual:@"Cell"]))))
    {
        // Button titles and row-template IDs repeat across distinct rows;
        // retain only a uniquely continuous region when siblings are disjoint.
        // Overlapping duplicates remain ambiguous. Never choose by query order.
        BOOL disjoint = YES;
        for(NSUInteger i = 0; i < matches.count && disjoint; i++)
            for(NSUInteger j = i + 1; j < matches.count && disjoint; j++)
            {
                PGElementNode *a = matches[i], *b = matches[j];
                CGRect ra = CGRectMake(a.rect.left, a.rect.top, a.rect.width, a.rect.height);
                CGRect rb = CGRectMake(b.rect.left, b.rect.top, b.rect.width, b.rect.height);
                CGRect inter = CGRectIntersection(ra, rb);
                if(!CGRectIsNull(inter) && !CGRectIsEmpty(inter)) disjoint = NO;
            }
        if(disjoint || _identifier.length == 0)
        {
            NSMutableArray *continuous = [NSMutableArray array];
            PGElementRect anchor = _hasPrevious ? _previous : _origin;
            for(PGElementNode *node in matches)
                if(PGTargetOverlaps(anchor, node.rect)) [continuous addObject:node];
            if(continuous.count == 1) { matches = continuous; spatialLabel = YES; }
        }
    }
    if(matches.count > 1) return [self cancel:@"ambiguous_target" now:now];
    if(matches.count == 0 && changedRow) return [self cancel:@"row_changed" now:now];
    PGElementNode *target = matches.firstObject;
    if(target != nil)
    {
        CGRect targetFrame = CGRectMake(target.rect.left, target.rect.top, target.rect.width, target.rect.height);
        double area = target.rect.width * (double)target.rect.height;
        for(PGElementNode *other in flat)
        {
            if(other == target || !other.visible || !(other.clickable || other.interactive) ||
               other.rect.width <= 0 || other.rect.height <= 0) continue;
            // Both nodes come from THIS observation. No saved generation is
            // compared across frames; an old decoration still blocks normally.
            if(PGTargetOwnsDecoration(target, other, flat)) continue;
            // A parent/container can enclose a valid child control. A different
            // control of comparable or smaller area intersecting the tap region
            // makes that region ambiguous, including purchase controls that the
            // ordinary eligibility filter deliberately excludes.
            CGRect cover = CGRectMake(other.rect.left, other.rect.top, other.rect.width, other.rect.height);
            // Area alone cannot establish a parent: a foreground panel can be
            // larger yet cover only part of a wide background control. Retain
            // the parent exception only for complete enclosure.
            if(other.rect.width * (double)other.rect.height > area * 1.1 && CGRectContainsRect(cover,targetFrame)) continue;
            CGRect overlap = CGRectIntersection(targetFrame, cover);
            // Named point-source Buttons and Cells bind through PGTargetBinding
            // and execute at the fresh frame center (or a clear Cell interior).
            // A corner-only overlap or non-centered Cell thumbnail cannot cover
            // that point. Clipped, anonymous or unsupported controls keep the
            // conservative whole-frame test used by random-point fallback.
            BOOL boundCenter = ([_type isEqual:@"Button"] || [_type isEqual:@"Cell"] || [_type isEqual:@"ocr-button"] ||
                ([_type isEqual:@"StaticText"] && target.clickable && target.interactive)) &&
                (_identifier.length > 0 || _label.length > 0) && target.geometry == nil;
            BOOL cellDecoration = [_type isEqual:@"Cell"] && [@[@"Image", @"Icon"] containsObject:other.type] &&
                CGRectContainsRect(targetFrame, cover) &&
                ![PGActionSafety nodeIsDestructive:other] &&
                [PGActionFilter includeNode:other kind:PGActionFilterEnabled visits:0];
            BOOL covered = boundCenter ? CGRectContainsPoint(cover,CGPointMake(CGRectGetMidX(targetFrame),CGRectGetMidY(targetFrame))) :
                (!CGRectIsNull(overlap) && !CGRectIsEmpty(overlap));
            if(cellDecoration && !covered) continue;
            if(covered)
            {
                if(boundCenter && [operate.act.uppercaseString isEqual:@"CLICK"] &&
                   (interiorOffset = [PGTargetReadiness interiorOffsetForTarget:target frame:targetFrame flatNodes:flat]) != nil)
                    continue;
                _cancellationEvidence = @{@"candidate": PGTargetDiagnosticNode(target),
                    @"blocker": PGTargetDiagnosticNode(other),
                    @"overlap_test": boundCenter ? @"bound_center" : @"frame_intersection",
                    @"evidence_basis": @"geometry_only", @"actual_receiver_known": @NO};
                return [self cancel:@"target_covered" now:now];
            }
            if(boundCenter && !CGRectIsNull(overlap) && !CGRectIsEmpty(overlap)) clearCenter = YES;
        }
    }
    if(target != nil && _hasPrevious && PGTargetSameRect(_previous, target.rect, 3))
    {
        operate.rect = target.rect;
        operate.name = target.type;
        operate.queryIdentifier = target.identifier.length > 0 ? target.identifier : nil;
        operate.queryText = target.label.length > 0 ? target.label : nil;
        operate.text = target.label.length > 0 ? target.label : target.value;
        operate.exactTarget = YES;
        operate.preparedTapOffset = interiorOffset;
        [self emit:@"ready" reason:interiorOffset != nil ? @"target_stable_interior_point" : (spatialLabel ? @"target_stable_spatial_label" :
            (clearCenter ? @"target_stable_clear_center" : @"target_stable")) now:now];
        _pendingOperate = nil;
        _hasPrevious = NO;
        return PGTargetReadinessReady;
    }
    if(_observations >= PGTargetObservationLimit) return [self cancel:target == nil ? @"target_missing" : @"target_unstable" now:now];
    _previous = target != nil ? target.rect : (PGElementRect){0, 0, 0, 0};
    _hasPrevious = target != nil;
    [self emit:@"wait" reason:target == nil ? @"target_missing" : (_observations == 1 ? @"first_observation" : @"target_moved") now:now];
    return PGTargetReadinessWait;
}

- (void)interrupt
{
    _cancellationEvidence = nil;
    _sourceRowEvidence=nil;_observedScopedRows=0;_observedExcludedLabels=0;
    if(_pendingOperate != nil)
    {
        _pendingOperate.preparedTapOffset = nil;
        // No clock read here: interruption is not another observation or a
        // completed wait, and must not invent a measured duration.
        if(self.eventHandler != nil) self.eventHandler(@{@"phase": @"interrupted", @"observations": @(_observations)});
        _pendingOperate = nil;
        _hasPrevious = NO;
    }
}

@end
