#import "PGRecoveryIdentity.h"
#import "PGStepScreen.h"
#import "PGTreeIntegrity.h"
#import "PGVisibilityEvidence.h"
#import "PGElementGeometry.h"
#import "PGHitTestEvidence.h"
#import "PGExplorationState.h"
#import <CommonCrypto/CommonDigest.h>

@implementation PGRecoveryIdentity
+ (NSString *)recoveryValueForNode:(PGElementNode *)node
{
    // A button counter, loading value or editable payload is observation churn,
    // not evidence of leaving the state a recovery tried to escape. Keep the
    // existing explicit state-control comparison; TYPE progress belongs to the
    // action outcome/planner, independently of this recovery comparison.
    NSString *type=node.type.lowercaseString ?: @"";
    if([type containsString:@"field"] || [type containsString:@"textview"] || [type containsString:@"search"]) return @"";
    for(NSString *part in @[@"switch",@"slider",@"stepper",@"picker"])
        if([type containsString:part]) return node.value ?: @"";
    return @"";
}
+ (BOOL)hasQualifiedNamedNode:(NSArray<PGElementNode *> *)nodes
{
    for(PGElementNode *node in nodes)
    {
        if([PGVisibilityEvidence denialForNode:node] || !node.enabled.boolValue ||
           (node.geometry!=nil && (node.geometry.clippedFrame==nil || ![node.geometry matchesRect:node.rect])) ||
           (node.hitTest!=nil && (!node.hitTest.reachable || ![node.hitTest matchesGeometry:node.geometry]))) continue;
        if((node.clickable || node.interactive) && (node.identifier.length || node.label.length)) return YES;
        if([self hasQualifiedNamedNode:node.children]) return YES;
    }
    return NO;
}
+ (NSString *)digest:(NSArray *)parts salt:(NSString *)salt
{
    NSMutableArray *serialized=[NSMutableArray array];
    for(NSArray *part in parts)
    {
        NSData *data=[NSJSONSerialization dataWithJSONObject:part options:0 error:nil];
        [serialized addObject:[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding]];
    }
    [serialized sortUsingSelector:@selector(compare:)];
    NSData *data=[[salt stringByAppendingString:[serialized componentsJoinedByString:@"\n"]] dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char digest[CC_SHA256_DIGEST_LENGTH]; CC_SHA256(data.bytes,(CC_LONG)data.length,digest);
    NSMutableString *key=[NSMutableString string];
    for(NSUInteger i=0;i<12;i++) [key appendFormat:@"%02x",digest[i]];
    return key;
}
+ (void)collectContent:(NSArray<PGElementNode *> *)nodes bodyPaths:(NSSet *)bodyPaths anchors:(NSMutableDictionary *)anchors controls:(NSMutableArray *)controls
{
    for(PGElementNode *node in nodes)
    {
        // A flattened snapshot cannot prove ancestry; require its separate
        // same-generation body fact below. Where ancestry exists, keep negatives.
        if([PGVisibilityEvidence denialForNode:node] || !node.enabled.boolValue || node.rect.width<=0 || node.rect.height<=0 ||
           (node.geometry!=nil && (node.geometry.clippedFrame==nil || ![node.geometry matchesRect:node.rect])) ||
           (node.hitTest!=nil && (!node.hitTest.reachable || ![node.hitTest matchesGeometry:node.geometry])) ||
           [@[@"NavigationBar",@"TabBar",@"Toolbar",@"ToolBar",@"StatusBar",@"Keyboard"] containsObject:node.type]) continue;
        if([bodyPaths containsObject:node.path] && [node.type isEqual:@"StaticText"] && !node.clickable && !node.interactive && node.label.length)
        {
            NSString *text=[node.label stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
            if(text.length) anchors[text]=@"";
        }
        if((node.clickable || node.interactive) && !node.identifier.length && !node.label.length)
            [controls addObject:@[@"control",node.type ?: @"",[self recoveryValueForNode:node],@(node.clickable),@(node.interactive)]];
        [self collectContent:node.children bodyPaths:bodyPaths anchors:anchors controls:controls];
    }
}
+ (NSDictionary *)evidenceForScreen:(PGStepScreen *)screen salt:(NSString *)salt
{
    NSDictionary *unknown=@{@"key":@"",@"identity":@{@"version":@1,@"basis":@"unknown",@"anchors":@0,@"controls":@0,@"origin_qualified":@NO}};
    if(screen.treeIntegrity!=nil && !screen.treeIntegrity.isValid) return unknown;
    NSMutableArray *parts=[NSMutableArray array];
    NSArray *flat=[NSOrderedSet orderedSetWithArray:[PGElementNode flattenedNodes:screen.nodes]].array;
    NSArray *pageAnchors=PGExplorationPageAnchors(flat);
    for(PGElementNode *node in flat)
    {
        // Compare semantic controls without treating their volatile payloads as
        // a new recovery destination. Geometry and pixels remain excluded.
        if(!node.visible || !(node.clickable || node.interactive) || (!node.identifier.length && !node.label.length)) continue;
        [parts addObject:@[node.type ?: @"",node.identifier ?: @"",node.controller ?: @"",
            PGExplorationLabelIdentity(node,flat,pageAnchors.count>=2),[self recoveryValueForNode:node]]];
    }
    PGStepSnapshot *snapshot=screen.capturedSnapshot;
    if(parts.count)
    {
        NSUInteger controlCount=parts.count;
        // Activity/controller retain real structural differences. Passive
        // text is content even with multiple corroborating labels; promoting
        // a live caption here could falsely confirm recovery and clear budgets.
        [parts addObject:@[@"page_activity",screen.activity ?: @""]];
        // The auxiliary exit path separately requires affirmative,
        // non-negative origin facts. This key never grants action permission.
        BOOL source=screen.usePoints && !screen.hierarchyUnread &&
            ([screen.source isEqual:@"stub"] || ([screen.source isEqual:@"snapshot"] && screen.hierarchyInspected &&
             screen.observationID.length && [snapshot.sourceObservationID isEqual:screen.observationID] && !snapshot.outside && !snapshot.failure.length));
        NSArray *originNodes=[screen.source isEqual:@"snapshot"] ? snapshot.nodes : screen.nodes;
        BOOL qualified=source && [self hasQualifiedNamedNode:originNodes];
        return @{@"key":[self digest:parts salt:salt],@"identity":@{@"version":@1,@"basis":@"named_interactive",
            @"anchors":@0,@"controls":@(controlCount),@"origin_qualified":@(qualified)}};
    }
    if(![screen.source isEqual:@"snapshot"] || !screen.usePoints || !screen.hierarchyInspected || screen.hierarchyUnread || screen.outside ||
       !screen.observationID.length || ![snapshot.sourceObservationID isEqual:screen.observationID] ||
       snapshot.navigationOnly==nil || snapshot.navigationOnly.boolValue || !snapshot.bodyAvailable || snapshot.outside || snapshot.failure.length) return unknown;
    NSArray *paths=snapshot.bodyTextPaths;
    if(paths==nil) return unknown;
    NSMutableDictionary *anchors=[NSMutableDictionary dictionary]; NSMutableArray *controls=[NSMutableArray array];
    // Only public semantic nodes from the read bound above; screen.nodes may
    // additionally contain pixel holes and may never supply positive anchors.
    [self collectContent:snapshot.nodes bodyPaths:[NSSet setWithArray:paths] anchors:anchors controls:controls];
    if(anchors.count<2 || controls.count==0) return unknown;
    NSUInteger textBudget=32768;
    for(NSString *text in anchors)
    {
        NSUInteger size=text.length+[anchors[text] length];
        if(size>textBudget) return unknown; // Unknown, never a truncated alias.
        textBudget-=size;
    }
    // Namespace auxiliary content separately from the named-control digest.
    for(NSString *text in anchors) [parts addObject:@[@"content",text,anchors[text]]];
    [parts addObjectsFromArray:controls];
    return @{@"key":[self digest:parts salt:[salt stringByAppendingString:@"anchored_content.v1\n"]],
        @"identity":@{@"version":@1,@"basis":@"anchored_content",@"anchors":@(anchors.count),@"controls":@(controls.count),@"origin_qualified":@NO}};
}
@end
