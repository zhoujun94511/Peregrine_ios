#import "PGActionFilter.h"
#import "PGOverlayRules.h"
#import "PGActionSafety.h"
#import "PGHitTestEvidence.h"
#import "PGVisibilityEvidence.h"

static NSInteger PGShareSheetSeen;

static const NSUInteger PGMembershipLabelLimit = 48;

static BOOL PGNodeIsMembershipEntry(PGElementNode *node)
{
    return [PGActionSafety nodeIsMembershipEntry:node];
}

static BOOL PGNodeIsPurchase(PGElementNode *node)
{
    return [PGActionSafety nodeIsPurchase:node];
}

static BOOL PGNodeIsShareEntry(PGElementNode *node)
{
    NSInteger seen = 0;
    @synchronized([PGActionFilter class])
    {
        seen = PGShareSheetSeen;
    }
    if(seen < 1)
    {
        return NO;
    }
    NSString *text = [NSString stringWithFormat:@"%@ %@ %@", node.label ?: @"", node.value ?: @"", node.identifier ?: @""];
    return [PGOverlayRules textIsShareEntry:text];
}

@implementation PGActionFilter

+ (void)noteShareSheetSeen
{
    @synchronized([PGActionFilter class])
    {
        PGShareSheetSeen = 1;
    }
}

+ (void)resetShareSheetState
{
    @synchronized([PGActionFilter class])
    {
        PGShareSheetSeen = 0;
    }
}

+ (BOOL)includeNode:(PGElementNode *)node kind:(PGActionFilterKind)kind visits:(NSInteger)visits
{
    return [self includeNode:node kind:kind visits:visits target:nil];
}

+ (BOOL)includeNode:(PGElementNode *)node
               kind:(PGActionFilterKind)kind
             visits:(NSInteger)visits
             target:(NSString *)target
{
    if(target.length > 0)
    {
        BOOL hit = [node.identifier isEqualToString:target]
            || [node.label containsString:target]
            || [node.value containsString:target]
            || [node.type containsString:target];
        if(!hit)
        {
            return NO;
        }
    }
    if(kind == PGActionFilterAll)
    {
        return YES;
    }
    BOOL sized = node.rect.width > 0 && node.rect.height > 0;
    BOOL valid = node.visible && sized;
    if(kind == PGActionFilterValid)
    {
        return valid;
    }
    BOOL enabled = valid && (node.clickable || node.interactive) && !PGNodeIsPurchase(node) && !PGNodeIsShareEntry(node) && ![PGActionSafety nodeIsDestructive:node];
    if(kind == PGActionFilterSceneEvidence) return enabled;
    enabled = enabled && [PGVisibilityEvidence denialForNode:node]==nil;
    enabled = enabled && (node.hitTest == nil || ([node.hitTest isKindOfClass:PGHitTestEvidence.class] &&
        [node.hitTest matchesGeometry:node.geometry] && node.hitTest.reachable));
    enabled = enabled && (node.enabled == nil || node.enabled.boolValue);
    if(kind == PGActionFilterEnabled)
    {
        return enabled;
    }
    return enabled && visits < 1;
}

+ (NSInteger)priorityForNode:(PGElementNode *)node
{
    if([PGActionSafety nodeIsExternalRisk:node])
    {
        return 1;
    }
    if([node.identifier hasPrefix:@"visual-icon:"])
    {
        NSString *vcls = [[node.identifier substringFromIndex:12] lowercaseString];
        if([vcls isEqualToString:@"close_icon"] || [vcls isEqualToString:@"skip_icon"]) return 6;
        if([vcls isEqualToString:@"more_menu"] || [vcls isEqualToString:@"tab_item"] || [vcls isEqualToString:@"button_text"]) return 5;
        if([vcls isEqualToString:@"list_card"] || [vcls isEqualToString:@"toggle_switch"] ||
           [vcls isEqualToString:@"play_pause"] || [vcls isEqualToString:@"back_icon"]) return 4;
        return 3;
    }
    NSString *type = node.type.lowercaseString ?: @"";
    if([type containsString:@"button"] || [type isEqualToString:@"tab"])
    {
        return 5;
    }
    if([type containsString:@"switch"] || [type isEqualToString:@"cell"])
    {
        return 4;
    }
    if([type containsString:@"field"] || [type containsString:@"textview"])
    {
        return 3;
    }
    if([type containsString:@"icon"])
    {
        return 4;
    }
    if([type containsString:@"dialog"])
    {
        return 3;
    }
    if([type containsString:@"webview"])
    {
        return 0;
    }
    if([type containsString:@"text"])
    {
        return 2;
    }
    return 1;
}

@end
