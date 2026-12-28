#import "PGElementQuery.h"
#import "PGTargetBinding.h"

static BOOL PGQuerySameRect(PGElementRect a, PGElementRect b)
{
    return a.left == b.left && a.top == b.top && a.width == b.width && a.height == b.height;
}

@implementation PGElementQuery

+ (PGElementNode *)nodeForOperate:(PGOperate *)operate inNodes:(NSArray<PGElementNode *> *)nodes
{
    NSString *expectedType = operate.sourceNodeType.length > 0 ? operate.sourceNodeType : operate.name;
    PGElementNode *found = nil;
    for(PGElementNode *node in [PGElementNode flattenedNodes:nodes])
    {
        if(expectedType.length > 0 && ![node.type isEqual:expectedType]) continue;
        if(!PGQuerySameRect(node.rect, operate.rect)) continue;
        if(operate.queryIdentifier.length > 0 && ![node.identifier isEqual:operate.queryIdentifier]) continue;
        if(operate.queryText.length > 0 && ![node.label isEqual:operate.queryText]) continue;
        if(found != nil) return nil;
        found = node;
    }
    return found;
}

+ (BOOL)requiresBindingForOperate:(PGOperate *)operate inNodes:(NSArray<PGElementNode *> *)nodes
{
    NSString *expectedType = operate.sourceNodeType.length > 0 ? operate.sourceNodeType : operate.name;
    if([PGTargetBinding supportsType:expectedType] &&
       (operate.queryIdentifier.length > 0 || operate.queryText.length > 0)) return YES;
    for(PGElementNode *node in [PGElementNode flattenedNodes:nodes])
        if((expectedType.length == 0 || [node.type isEqual:expectedType]) &&
           PGQuerySameRect(node.rect, operate.rect) && [PGTargetBinding supportsNode:node]) return YES;
    return NO;
}

+ (XCUIElement *)elementMatchingNode:(PGElementNode *)node inApplication:(XCUIApplication *)application frame:(CGRect *)frame
{
    PGTargetBinding *binding = [PGTargetBinding bindNode:node inApplication:application];
    if(frame != NULL) *frame = binding.frame;
    return binding.element;
}

@end
