#import "PGFormExit.h"
@implementation PGFormExit
+ (BOOL)isEntryAccessory:(PGElementNode *)candidate inNodes:(NSArray<PGElementNode *> *)nodes
{
    if(candidate.rect.width <= 0 || candidate.rect.height <= 0) return NO;
    double x = candidate.rect.left + candidate.rect.width / 2.0;
    double y = candidate.rect.top + candidate.rect.height / 2.0;
    for(PGElementNode *entry in [PGElementNode flattenedNodes:nodes])
    {
        NSString *type = entry.type.lowercaseString;
        if(!entry.visible || entry.rect.width <= 0 || entry.rect.height <= 0 ||
           !([type containsString:@"field"] || [type containsString:@"textview"])) continue;
        // A small accessory can sit just beyond the text-field frame. Keep the
        // vertical band strict so a page's top X above the field remains valid.
        double margin = MIN(24.0, entry.rect.height / 2.0);
        if(candidate.rect.width <= 72 && candidate.rect.height <= 72 &&
           x >= entry.rect.left - margin && x <= entry.rect.left + entry.rect.width + margin &&
           y >= entry.rect.top && y <= entry.rect.top + entry.rect.height) return YES;
    }
    return NO;
}
@end
