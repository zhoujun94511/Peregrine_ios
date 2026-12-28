#import "PGVisibilityEvidence.h"
#import "PGOperate.h"
#import <CoreFoundation/CoreFoundation.h>

@implementation PGVisibilityEvidence
+ (instancetype)evidenceFromFields:(id)fields
{
    if(![fields isKindOfClass:NSDictionary.class] || [fields count]!=3) return nil;
    id version=fields[@"version"],basis=fields[@"basis"],state=fields[@"state"];
    if(![version isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)version)==CFBooleanGetTypeID() ||
        CFNumberIsFloatType((__bridge CFNumberRef)version) || ![version isEqual:@1] ||
        ![@[@"public_snapshot",@"uikit_hierarchy",@"pixels"] containsObject:basis] ||
        ![@[@"unknown",@"not_present"] containsObject:state] ||
        ([state isEqual:@"not_present"] && ![basis isEqual:@"uikit_hierarchy"])) return nil;
    PGVisibilityEvidence *evidence=[self new];evidence->_basis=[basis copy];
    evidence->_knownAbsent=[state isEqual:@"not_present"];return evidence;
}
- (NSDictionary *)fields
{ return self.isValid ? @{@"version":@1,@"basis":self.basis,@"state":self.knownAbsent?@"not_present":@"unknown"} : @{}; }
- (BOOL)isValid
{ return [@[@"public_snapshot",@"uikit_hierarchy",@"pixels"] containsObject:self.basis] && (!self.knownAbsent || [self.basis isEqual:@"uikit_hierarchy"]); }
+ (NSString *)denialForNode:(PGElementNode *)node
{
    if(node.visibility!=nil && (![node.visibility isKindOfClass:self] || !node.visibility.isValid)) return @"invalid_source_visibility";
    if(!node.visible || node.visibility.knownAbsent) return @"source_not_visible";
    return nil;
}
+ (NSString *)denialForOperate:(PGOperate *)operate nodes:(NSArray<PGElementNode *> *)nodes
{
    if(![@[@"CLICK",@"CLICK_ID",@"CLICK_TEXT",@"TYPE",@"LONG_PRESS",@"DOUBLE_TAP"] containsObject:operate.act.uppercaseString]) return nil;
    PGElementNode *selected=nil;
    NSUInteger matchesCount=0;
    BOOL negative=NO;
    BOOL query=operate.queryIdentifier.length>0 || operate.queryText.length>0;
    NSString *expectedType=operate.sourceNodeType.length>0 ? operate.sourceNodeType : operate.name;
    for(PGElementNode *node in [PGElementNode flattenedNodes:nodes])
    {
        BOOL resolvedQuery=query && !operate.exactTarget;
        if(!resolvedQuery && expectedType.length>0 && ![expectedType isEqual:node.type]) continue;
        // Use the actual command parser's source predicate: it accepts text
        // substrings in label/value/type and ignores name for ordinary queries.
        // This call only identifies this node; descendants are visited below.
        BOOL matches=resolvedQuery ?
            [PGElementNode nodeInNodes:@[node] matchingIdentifier:operate.queryIdentifier text:operate.queryText]==node : query ?
            (operate.queryIdentifier.length==0 || [operate.queryIdentifier isEqual:node.identifier]) &&
            (operate.queryText.length==0 || [operate.queryText isEqual:node.label] || [operate.queryText isEqual:node.value]) :
            operate.rect.left==node.rect.left && operate.rect.top==node.rect.top &&
            operate.rect.width==node.rect.width && operate.rect.height==node.rect.height;
        if(!query && !matches && operate.rect.width==1 && operate.rect.height==1 && node.rect.width>0 && node.rect.height>0)
            matches=operate.rect.left==node.rect.left+node.rect.width/2.0 && operate.rect.top==node.rect.top+node.rect.height/2.0;
        if(!matches) continue;
        // Do not prefilter duplicate sources by evidence to manufacture identity.
        if(selected!=nil && !resolvedQuery) return nil;
        matchesCount++;
        negative=negative || [self denialForNode:node]!=nil;
        selected=node;
    }
    if(matchesCount>1) return negative ? @"ambiguous_source_visibility" : nil;
    return selected ? [self denialForNode:selected] : nil;
}
+ (NSDictionary *)countsInNodes:(NSArray<PGElementNode *> *)nodes
{
    NSUInteger unknown=0,absent=0,invalid=0;
    NSMutableDictionary *basis=[@{@"public_snapshot":@0,@"uikit_hierarchy":@0,@"pixels":@0,@"legacy":@0} mutableCopy];
    for(PGElementNode *node in [PGElementNode flattenedNodes:nodes])
    {
        if(!node.clickable && !node.interactive && !node.scrollable) continue;
        BOOL valid=[node.visibility isKindOfClass:self] && node.visibility.isValid;
        NSString *key=valid?node.visibility.basis:@"legacy";
        basis[key]=@([basis[key] unsignedIntegerValue]+1);
        if(node.visibility!=nil && !valid) invalid++;
        else if(!node.visible || node.visibility.knownAbsent) absent++;
        else unknown++;
    }
    return @{@"version":@1,@"scope":@"semantic_interactive_nodes",@"unknown":@(unknown),@"not_present":@(absent),@"invalid":@(invalid),@"basis":[basis copy]};
}
@end
