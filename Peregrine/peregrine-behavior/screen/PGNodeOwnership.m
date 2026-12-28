#import "PGNodeOwnership.h"
#import "PGElementTree.h"
#import <CoreFoundation/CoreFoundation.h>

static BOOL PGOwnershipPath(id value)
{
    if(![value isKindOfClass:NSString.class] || [value length] == 0 || [value length] > 1024) return NO;
    NSArray<NSString *> *parts = [value componentsSeparatedByString:@"/"];
    if(parts.count > 64 || ![parts.firstObject isEqual:@"0"]) return NO;
    for(NSString *part in parts)
    {
        if(part.length == 0 || part.length > 20 || (part.length > 1 && [part hasPrefix:@"0"])) return NO;
        for(NSUInteger i = 0; i < part.length; i++)
            if([part characterAtIndex:i] < '0' || [part characterAtIndex:i] > '9') return NO;
    }
    return YES;
}

@implementation PGNodeOwnership
{
    NSDictionary *_fields;
}
+ (instancetype)ownershipFromFields:(id)fields
{
    if(![fields isKindOfClass:NSDictionary.class] || [fields count] != 5) return nil;
    id version = fields[@"version"], generation = fields[@"generation"];
    id path = fields[@"path"], owner = fields[@"ownerPath"];
    if(![version isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)version) == CFBooleanGetTypeID() ||
       CFNumberIsFloatType((__bridge CFNumberRef)version) || ![version isEqual:@1] ||
       ![fields[@"basis"] isEqual:@"public_snapshot"] ||
       ![generation isKindOfClass:NSString.class] || [generation length] == 0 || [generation length] > 256 ||
       !PGOwnershipPath(path)) return nil;
    // The slash boundary rules out self, siblings and numeric-prefix matches.
    if(owner != NSNull.null && (!PGOwnershipPath(owner) || ![path hasPrefix:[owner stringByAppendingString:@"/"]])) return nil;
    PGNodeOwnership *value = [self new];
    value->_fields = @{@"version":@1, @"basis":@"public_snapshot", @"generation":[generation copy],
        @"path":[path copy], @"ownerPath":owner == NSNull.null ? NSNull.null : [owner copy]};
    return value;
}
+ (instancetype)ownershipWithGeneration:(NSString *)generation path:(NSString *)path ownerPath:(NSString *)ownerPath
{
    if(generation == nil || path == nil) return nil;
    return [self ownershipFromFields:@{@"version":@1, @"basis":@"public_snapshot", @"generation":generation,
        @"path":path, @"ownerPath":ownerPath ?: NSNull.null}];
}
- (NSDictionary *)fields { return _fields ?: @{}; }
- (BOOL)isOwnedBy:(PGNodeOwnership *)owner
{
    if(![owner isKindOfClass:PGNodeOwnership.class] || _fields.count == 0 || owner->_fields.count == 0) return NO;
    return [_fields[@"generation"] isEqual:owner->_fields[@"generation"]] &&
        [_fields[@"ownerPath"] isEqual:owner->_fields[@"path"]];
}
+ (PGElementNode *)uniqueLayoutOwner:(PGElementNode *)node inNodes:(NSArray<PGElementNode *> *)nodes
{
    NSDictionary *nodeFields = node.ownership.fields;
    if(!node.visible || node.rect.width <= 0 || node.rect.height <= 0 ||
       node.identifier.length || node.value.length || node.scrollable ||
       nodeFields.count == 0) return nil;
    id nodeGen = nodeFields[@"generation"];
    id nodePath = nodeFields[@"path"];
    id nodeOwnerPath = nodeFields[@"ownerPath"];
    if(nodeGen == nil || nodePath == nil || nodeOwnerPath == nil) return nil;
    PGElementNode *owner = nil;
    NSUInteger childCount = 0, ownerCount = 0;
    // Count ancestry in the full observation BEFORE testing owner eligibility.
    // A hidden or disabled duplicate must not make the remaining owner unique.
    for(PGElementNode *candidate in nodes)
    {
        NSDictionary *candFields = candidate.ownership.fields;
        if(candFields.count == 0 || ![candFields[@"generation"] isEqual:nodeGen]) continue;
        id candPath = candFields[@"path"];
        if([candPath isEqual:nodePath]) childCount++;
        if([candPath isEqual:nodeOwnerPath])
        {owner = candidate; ownerCount++;}
    }
    if(childCount != 1 || ownerCount != 1 || ![node.ownership isOwnedBy:owner.ownership] ||
       !owner.visible || owner.rect.width <= 0 || owner.rect.height <= 0 ||
       !([owner.type isEqual:@"Button"] || [owner.type isEqual:@"Switch"] || [owner.type isEqual:@"Link"] ||
         [owner.type isEqual:@"ToolbarButton"] || [owner.type isEqual:@"MenuItem"]) ||
       ![node.controller isEqual:owner.controller] ||
       (node.enabled != nil && owner.enabled != nil && ![node.enabled isEqual:owner.enabled])) return nil;
    return owner;
}
+ (PGElementNode *)controlOwningLayoutImage:(PGElementNode *)node inNodes:(NSArray<PGElementNode *> *)nodes
{
    if(!([node.type isEqual:@"Image"] || [node.type isEqual:@"Icon"])) return nil;
    PGElementNode *owner=[self uniqueLayoutOwner:node inNodes:nodes];
    // The owner must itself support the topology. A passive wrapper cannot
    // remove the only operable child and turn a readable page into unknown.
    return owner.clickable || owner.interactive ? owner : nil;
}
+ (PGElementNode *)controlOwningRedundantDecoration:(PGElementNode *)node inNodes:(NSArray<PGElementNode *> *)nodes
{
    BOOL caption = [node.type isEqual:@"StaticText"] && !node.clickable && !node.interactive;
    if(!([node.type isEqual:@"Image"] || [node.type isEqual:@"Icon"] || caption) || node.label.length == 0) return nil;
    PGElementNode *owner = [self uniqueLayoutOwner:node inNodes:nodes];
    if(owner == nil || ![node.label isEqual:owner.label]) return nil;
    // Use doubles before addition to avoid overflowing malformed integer bounds.
    if(node.rect.left < owner.rect.left || node.rect.top < owner.rect.top ||
       (double)node.rect.left + node.rect.width > (double)owner.rect.left + owner.rect.width ||
       (double)node.rect.top + node.rect.height > (double)owner.rect.top + owner.rect.height) return nil;
    return owner;
}
@end
