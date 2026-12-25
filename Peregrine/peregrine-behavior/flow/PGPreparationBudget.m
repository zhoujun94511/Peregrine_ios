#import "PGPreparationBudget.h"
#import "PGActionFilter.h"
#import <CommonCrypto/CommonDigest.h>
#import <math.h>

static const NSUInteger PGPrepareCooldownObservations = 3;
static const NSTimeInterval PGPrepareCooldownSeconds = 2;
static const NSUInteger PGPrepareFailureLimit = 4;
static const NSUInteger PGPrepareObservationLimit = 8;
static const NSTimeInterval PGPrepareStallSeconds = 4;
static BOOL PGPrepareSameRect(PGElementRect a, PGElementRect b)
{ return a.left==b.left && a.top==b.top && a.width==b.width && a.height==b.height; }

@implementation PGPreparationBudget
{
    NSTimeInterval (^_clock)(void);
    NSString *_salt, *_page, *_source;
    NSArray<PGElementNode *> *_nodes;
    NSMutableArray<NSDictionary *> *_cooldowns;
    NSDictionary *_target;
    PGOperate *_plan;
    NSCountedSet<NSString *> *_layoutAnchors;
    NSDictionary<NSString *, NSArray<NSString *> *> *_layoutRects;
    NSUInteger _observation, _failures, _stallObservations;
    NSTimeInterval _started;
    BOOL _exhaustionIssued, _pageAttempt, _pageGraceUsed, _allowsBoundCenter;
}
- (instancetype)initWithClock:(NSTimeInterval (^)(void))clock
{
    if((self=[super init])) {_clock=[clock copy];_salt=NSUUID.UUID.UUIDString;_cooldowns=[NSMutableArray array];}
    return self;
}
- (BOOL)hasFailures { return _failures > 0; }
- (BOOL)exhaustionIssued { return _exhaustionIssued; }
- (NSString *)digest:(id)parts
{
    NSData *data=[NSJSONSerialization dataWithJSONObject:@[_salt,parts] options:0 error:NULL];
    unsigned char bytes[CC_SHA256_DIGEST_LENGTH];CC_SHA256(data.bytes,(CC_LONG)data.length,bytes);
    NSMutableString *key=[NSMutableString stringWithString:@"p:"];
    for(NSUInteger i=0;i<sizeof(bytes);i++) [key appendFormat:@"%02x",bytes[i]];
    return key;
}
- (NSArray *)semantics:(PGElementNode *)node
{ return @[node.controller ?: @"",node.type ?: @"",node.identifier ?: @"",node.label ?: @""]; }
- (NSDictionary *)target:(PGElementNode *)node
{
    return @{@"semantic":[self digest:[self semantics:node]],
        @"rect":@[@(node.rect.left),@(node.rect.top),@(node.rect.width),@(node.rect.height)]};
}
- (NSString *)layoutOwnerKey:(PGElementNode *)owner nodes:(NSArray<PGElementNode *> *)nodes
{
    NSDictionary *target=[self target:owner];NSUInteger count=0;
    for(PGElementNode *node in nodes)
        if([[self semantics:node] isEqual:[self semantics:owner]]) count++;
    // A uniquely named control is not tied to an exact drawing coordinate.
    // Anonymous/repeated controls retain their conservative spatial anchor.
    return [self digest:@[target[@"semantic"],count==1 && (owner.identifier.length || owner.label.length) ? @[] : target[@"rect"]]];
}
- (BOOL)matches:(NSDictionary *)a target:(NSDictionary *)b
{
    if(![a[@"semantic"] isEqual:b[@"semantic"]]) return NO;
    NSArray *x=a[@"rect"],*y=b[@"rect"];
    for(NSUInteger i=0;i<4;i++) if(labs([x[i] integerValue]-[y[i] integerValue])>3) return NO;
    return YES;
}
- (BOOL)uniqueCenterTarget:(PGElementNode *)target nodes:(NSArray<PGElementNode *> *)nodes
{
    if(![target.type isEqual:@"Button"] || !(target.identifier.length || target.label.length) || target.geometry!=nil ||
       ![PGActionFilter includeNode:target kind:PGActionFilterEnabled visits:0]) return NO;
    for(PGElementNode *node in nodes)
    {
        if(node==target) continue;
        // Hidden/disabled duplicates and independent same-frame nodes cannot
        // gain uniqueness through the candidate eligibility filter.
        if(PGPrepareSameRect(node.rect,target.rect)) return NO;
        if(target.identifier.length ? [node.identifier isEqual:target.identifier] :
           ([node.type isEqual:@"Button"] && [node.label isEqual:target.label])) return NO;
    }
    return YES;
}
- (PGElementNode *)continuousCenterTarget:(NSArray<PGElementNode *> *)nodes allowed:(BOOL)allowed
{
    if(!allowed || ![_target[@"bound_center"] boolValue] ||
       ![@[@"CLICK",@"DOUBLE_TAP",@"LONG_PRESS"] containsObject:_plan.act.uppercaseString ?: @""]) return nil;
    PGElementNode *found=nil;
    for(PGElementNode *node in nodes)
        if([[self digest:[self semantics:node]] isEqual:_target[@"semantic"]])
        {if(found!=nil) return nil;found=node;}
    // Exact source geometry only. Even a one-point movement must use the old
    // whole-frame boundary, not an obsolete center or a renewed source seed.
    return found && [[self target:found][@"rect"] isEqual:_target[@"rect"]] &&
        [self uniqueCenterTarget:found nodes:nodes] ? found : nil;
}
- (void)emit:(NSString *)stage source:(NSString *)source fields:(NSDictionary *)fields
{
    if(!self.eventHandler) return;
    NSMutableDictionary *row=[@{@"stage":stage,@"advance_source":source,@"page_key":_page ?: @"",
        @"source":_source ?: @"",@"failures":@(_failures),@"stall_observations":@(_stallObservations),
        @"failure_limit":@(PGPrepareFailureLimit),@"observation_limit":@(PGPrepareObservationLimit),
        @"elapsed_ms":@(_failures ? (NSInteger)(MAX(0,_clock()-_started)*1000) : 0)} mutableCopy];
    [row addEntriesFromDictionary:fields ?: @{}];self.eventHandler(row);
}
- (BOOL)observeNodes:(NSArray<PGElementNode *> *)nodes activity:(NSString *)activity source:(NSString *)source readable:(BOOL)readable
{
    return [self observeNodes:nodes activity:activity source:source readable:readable allowsBoundCenter:NO];
}
- (BOOL)observeNodes:(NSArray<PGElementNode *> *)nodes activity:(NSString *)activity source:(NSString *)source readable:(BOOL)readable allowsBoundCenter:(BOOL)allowsBoundCenter
{
    if(!readable || nodes.count==0) {BOOL had=_page!=nil;[self interrupt];return had;}
    source=source ?: @"";
    NSMutableArray *shape=[NSMutableArray array];
    NSCountedSet<NSString *> *layout=[NSCountedSet new];
    NSMutableDictionary<NSString *, NSMutableArray<NSString *> *> *layoutRects=[NSMutableDictionary new];
    NSMutableArray<PGElementNode *> *layoutNodes=[NSMutableArray new];
    NSMutableArray<NSString *> *layoutKeys=[NSMutableArray new];
    BOOL hasRedundantImage=NO;
    NSArray<PGElementNode *> *flat=[PGElementNode flattenedNodes:nodes];
    for(PGElementNode *n in flat)
    {
        BOOL image=[n.type isEqual:@"Image"] || [n.type isEqual:@"Icon"];
        PGElementNode *redundant=image ? [PGNodeOwnership controlOwningRedundantDecoration:n inNodes:flat] : nil;
        // Classification evidence comes from the complete visible tree, even
        // when a producer stops marking that drawing as an action candidate.
        if(redundant) hasRedundantImage=YES;
        if(!n.visible || !(n.clickable || n.interactive)) continue;
        // Layout ancestry cannot supply a target or exempt an image from
        // readiness. Retain the full current nodes for those stronger checks.
        if(redundant || (!image && [PGNodeOwnership controlOwningRedundantDecoration:n inNodes:flat])) continue;
        PGElementNode *owner=[PGNodeOwnership controlOwningLayoutImage:n inNodes:flat];
        if(owner)
        {
            // A fixed, bounded relationship may move or temporarily disappear.
            // New text/owner/independent state is not that same relationship.
            NSString *key=[self digest:@[[self semantics:n],[self layoutOwnerKey:owner nodes:flat]]];
            [layout addObject:key];[layoutNodes addObject:n];[layoutKeys addObject:key];
            if(layoutRects[key]==nil) layoutRects[key]=[NSMutableArray new];
            [layoutRects[key] addObject:[self digest:[self target:n]]];
            continue;
        }
        // Decorative labels/counters, path, geometry and values do not define
        // this short candidate scope. This is not global page identity.
        NSData *data=[NSJSONSerialization dataWithJSONObject:[self semantics:n] options:0 error:NULL];
        [shape addObject:[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding]];
    }
    NSString *page=[self digest:@[activity ?: @"",[shape sortedArrayUsingSelector:@selector(compare:)]]];
    BOOL sourceBoundary=_source!=nil && ![_source isEqual:source];
    BOOL boundary=sourceBoundary || (_page!=nil && ![_page isEqual:page]);
    BOOL relationshipChanged=NO, targetRegionChanged=NO, ambiguousClassification=NO;
    allowsBoundCenter=allowsBoundCenter && [source isEqual:@"snapshot"];
    PGElementNode *centerTarget=_plan ? [self continuousCenterTarget:flat allowed:allowsBoundCenter] : nil;
    NSUInteger edgeOverlaps=0;
    if(_page!=nil && !boundary)
    {
        for(NSString *key in layout)
            if([layout countForObject:key]>[_layoutAnchors countForObject:key]) {relationshipChanged=YES;break;}
        // Without independent image IDs, disappearance and conversion into an
        // existing redundant drawing can be indistinguishable (even with an
        // owner change or offsetting counts). Preserve the old refusal in that
        // mixed case; never use net redundant counts to invent continuity.
        if(hasRedundantImage) for(NSString *key in _layoutAnchors)
            if([layout countForObject:key]<[_layoutAnchors countForObject:key]) {ambiguousClassification=YES;break;}
        // Preserve newly covered centers even for same-owner drawings that
        // Readiness otherwise ignores. A fixed uniquely bound Button may keep
        // waiting across an edge-only intersection; all other targets retain
        // the conservative whole-frame rule.
        for(NSUInteger i=0;_plan!=nil && i<layoutNodes.count;i++)
        {
            NSString *key=layoutKeys[i];
            NSArray *before=[_layoutRects[key] sortedArrayUsingSelector:@selector(compare:)];
            NSArray *after=[layoutRects[key] sortedArrayUsingSelector:@selector(compare:)];
            if([before isEqual:after]) continue;
            PGElementRect a=_plan.rect,b=layoutNodes[i].rect;
            if(a.width>0 && a.height>0 && b.width>0 && b.height>0 &&
               (double)a.left+a.width>b.left && (double)b.left+b.width>a.left &&
               (double)a.top+a.height>b.top && (double)b.top+b.height>a.top)
            {
                CGRect cover=CGRectMake(b.left,b.top,b.width,b.height);
                if(centerTarget && !CGRectContainsPoint(cover,CGPointMake(centerTarget.rect.left+centerTarget.rect.width/2.0,
                                                                          centerTarget.rect.top+centerTarget.rect.height/2.0)))
                {edgeOverlaps++;continue;}
                targetRegionChanged=YES;break;
            }
        }
    }
    BOOL layoutBoundary=relationshipChanged || targetRegionChanged || ambiguousClassification;
    boundary=boundary || layoutBoundary;
    if(_page==nil || boundary) _layoutAnchors=layout;
    _layoutRects=layoutRects;
    if(layoutBoundary) [self emit:@"layout_boundary" source:@"candidate_observation" fields:
        @{@"reason":ambiguousClassification ? @"ambiguous_image_classification" :
            (relationshipChanged ? @"image_relationship_changed" : @"target_region_changed")}];
    if(!boundary && edgeOverlaps) [self emit:@"layout_continuity" source:@"candidate_observation" fields:
        @{@"reason":@"clear_bound_center",@"overlap_test":@"bound_center",@"edge_overlaps":@(edgeOverlaps),
          @"action_id":_plan.actionID ?: @"",@"target":_target[@"rect"],
          @"evidence_basis":@"geometry_only",@"actual_receiver_known":@NO}];
    if(boundary)
    {
        // A source/page boundary releases target authority, not continuous
        // failure accounting. Alternating producers cannot renew this budget.
        [_cooldowns removeAllObjects];_target=nil;_plan=nil;_pageAttempt=YES;
    }
    _page=page;_source=[source copy];_nodes=nodes;_allowsBoundCenter=allowsBoundCenter;_observation++;
    if(_failures) _stallObservations++;
    NSTimeInterval now=_clock();
    NSIndexSet *expired=[_cooldowns indexesOfObjectsPassingTest:^BOOL(NSDictionary *entry,NSUInteger index,BOOL *stop) {
        return self->_observation>=[entry[@"until_observation"] unsignedIntegerValue] ||
            now>=[entry[@"until_time"] doubleValue] || now<[entry[@"started"] doubleValue];
    }];
    if(expired.count) {[self emit:@"retry_allowed" source:@"cooldown_expired" fields:@{@"count":@(expired.count)}];[_cooldowns removeObjectsAtIndexes:expired];}
    return boundary;
}
- (BOOL)observeUnknownSource:(NSString *)source
{
    source=source ?: @"";
    BOOL sourceBoundary=_source!=nil && ![_source isEqual:source];
    BOOL boundary=sourceBoundary || _page!=nil;
    // Pixel refreshes and unavailable semantic candidates are not progress.
    // Release target-local authority even across sources, retaining only the
    // ordinary failure budget. Unknown itself earns no candidate grace.
    _source=[source copy];_page=nil;_nodes=@[];_target=nil;_plan=nil;_layoutAnchors=nil;_layoutRects=nil;_allowsBoundCenter=NO;
    _pageAttempt=NO;
    [_cooldowns removeAllObjects];_observation++;
    if(_failures) _stallObservations++;
    return boundary;
}
- (void)beginOperate:(PGOperate *)operate nodes:(NSArray<PGElementNode *> *)nodes
{
    if(_plan==operate) return;
    _plan=operate;_target=nil;
    NSMutableArray *matches=[NSMutableArray array];
    for(PGElementNode *n in [PGElementNode flattenedNodes:nodes])
    {
        if(![PGActionFilter includeNode:n kind:PGActionFilterEnabled visits:0]) continue;
        if(n.rect.left!=operate.rect.left || n.rect.top!=operate.rect.top || n.rect.width!=operate.rect.width || n.rect.height!=operate.rect.height) continue;
        if(operate.queryIdentifier.length && ![operate.queryIdentifier isEqual:n.identifier]) continue;
        if(operate.queryText.length && ![operate.queryText isEqual:n.label]) continue;
        if(operate.name.length && ![operate.name isEqual:n.type]) continue;
        [matches addObject:n];
    }
    // Ambiguous source geometry is never promoted into a broad target ban.
    if(matches.count==1)
    {
        PGElementNode *seed=matches.firstObject;NSMutableDictionary *target=[[self target:seed] mutableCopy];
        target[@"bound_center"]=@(_allowsBoundCenter && [self uniqueCenterTarget:seed nodes:[PGElementNode flattenedNodes:nodes]]);
        _target=target;
    }
}
- (void)cancelOperate:(PGOperate *)operate reason:(NSString *)reason
{
    if(!_failures) {_started=_clock();_stallObservations=0;}
    _failures++;
    NSMutableDictionary *fields=[@{@"reason":reason ?: @"unknown",@"act":operate.act ?: @"",
        @"action_id":operate.actionID ?: @"",@"query_identifier":operate.queryIdentifier ?: @"",
        @"query_text":operate.queryText ?: @"",@"target":@[@(operate.rect.left),@(operate.rect.top),@(operate.rect.width),@(operate.rect.height)],
        @"cooldown_observations":@(PGPrepareCooldownObservations),@"cooldown_ms":@((NSInteger)(PGPrepareCooldownSeconds*1000)),
        @"target_resolved":@(_target!=nil)} mutableCopy];
    if(_target && _page)
    {
        NSMutableDictionary *entry=[_target mutableCopy];entry[@"until_observation"]=@(_observation+PGPrepareCooldownObservations);
        entry[@"started"]=@(_clock());entry[@"until_time"]=@(_clock()+PGPrepareCooldownSeconds);
        // A page has a bounded short memory even with a large changing tree.
        if(_cooldowns.count>=64) [_cooldowns removeObjectAtIndex:0];
        [_cooldowns addObject:entry];fields[@"candidate_key"]=_target[@"semantic"];
    }
    [self emit:@"cancelled" source:@"prepare_failure" fields:fields];_plan=nil;_target=nil;
}
- (BOOL)shouldAvoidNode:(PGElementNode *)node
{
    if(_cooldowns.count==0) return NO;
    NSDictionary *target=[self target:node];NSTimeInterval now=_clock();
    for(NSDictionary *entry in _cooldowns)
        if(_observation<[entry[@"until_observation"] unsignedIntegerValue] && now<[entry[@"until_time"] doubleValue] &&
           now>=[entry[@"started"] doubleValue] && [self matches:entry target:target]) return YES;
    return NO;
}
- (BOOL)shouldHoldFallback:(PGOperate *)operate
{
    return [self shouldHoldFallback:operate candidateNodes:_nodes];
}
- (BOOL)shouldHoldFallback:(PGOperate *)operate candidateNodes:(NSArray<PGElementNode *> *)nodes
{
    if(!_failures || !([operate.act isEqual:@"BACK"] || operate.act.length==0)) return NO;
    BOOL cooling=NO;
    for(PGElementNode *n in [PGElementNode flattenedNodes:nodes])
    {
        if(![PGActionFilter includeNode:n kind:PGActionFilterEnabled visits:0]) continue;
        if(![self shouldAvoidNode:n]) return NO;
        cooling=YES;
    }
    if(cooling) [self emit:@"waiting" source:@"no_candidate" fields:@{@"reason":@"all_candidates_cooling"}];
    return cooling;
}
- (BOOL)consumeExhaustion
{
    return [self consumeExhaustionWithPreparationOpportunity:NO];
}
- (BOOL)consumeExhaustionWithPreparationOpportunity:(BOOL)opportunity
{
    if(!_failures || _exhaustionIssued) return NO;
    NSTimeInterval elapsed=_clock()-_started;
    if(_failures<PGPrepareFailureLimit && _stallObservations<PGPrepareObservationLimit && elapsed<PGPrepareStallSeconds && elapsed>=0) return NO;
    if((_pageAttempt || opportunity) && !_pageGraceUsed)
    {
        // Permit one new-page candidate attempt, bounded across label churn.
        NSString *reason = _pageAttempt ? @"new_candidate_scope" : @"current_preparable_candidate";
        _pageAttempt=NO;_pageGraceUsed=YES;
        [self emit:@"page_attempt" source:@"prepare_failure" fields:@{@"reason":reason}];return NO;
    }
    _exhaustionIssued=YES;
    [self emit:@"exhausted" source:@"prepare_failure" fields:@{@"recovery":@"BACK",@"time_limit_ms":@((NSInteger)(PGPrepareStallSeconds*1000))}];return YES;
}
- (void)noteExecutionSucceeded:(BOOL)succeeded
{
    if(!succeeded) return;
    if(_exhaustionIssued) return; // Observe progress before granting another escape budget.
    if(_failures) [self emit:@"execution" source:@"execution" fields:@{@"reason":@"successful_injection"}];
    _failures=0;_stallObservations=0;_exhaustionIssued=NO;_plan=nil;_target=nil;_pageAttempt=NO;_pageGraceUsed=NO;
}
- (void)noteRecoveryReturned
{
    if(!_failures) return;
    _exhaustionIssued=YES;
    _plan=nil;_target=nil;
    [self emit:@"recovery_retained" source:@"recovery_command" fields:@{@"reason":@"awaiting_confirmed_progress"}];
}
- (void)noteConfirmedProgress
{
    if(!_failures) return;
    [self emit:@"progress" source:@"observation" fields:@{@"reason":@"confirmed_progress"}];
    _failures=0;_stallObservations=0;_exhaustionIssued=NO;_plan=nil;_target=nil;_pageAttempt=NO;_pageGraceUsed=NO;
    [_cooldowns removeAllObjects];
}
- (void)interrupt
{
    _page=nil;_source=nil;_nodes=nil;_target=nil;_plan=nil;_layoutAnchors=nil;_layoutRects=nil;_allowsBoundCenter=NO;
    [_cooldowns removeAllObjects];_failures=0;_stallObservations=0;_observation=0;_exhaustionIssued=NO;
    _pageAttempt=NO;_pageGraceUsed=NO;
}
@end
