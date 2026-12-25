#import "PGAlertChoice.h"
#import "PGOverlayRules.h"

@implementation PGAlertChoice

+ (BOOL)isUnsafeLabel:(NSString *)label
{
    return [PGOverlayRules textIsDestructive:label] ||
        [PGOverlayRules textIsPurchase:label] || [PGOverlayRules textIsInstall:label];
}

+ (BOOL)label:(NSString *)label matchesDismissLabels:(NSArray<NSString *> *)dismissLabels
{
    NSString *trimmed = [label stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    for(NSString *dismiss in dismissLabels)
        if([trimmed caseInsensitiveCompare:dismiss] == NSOrderedSame) return YES;
    return NO;
}

+ (NSNumber *)indexForLabels:(NSArray<NSString *> *)labels
              dismissLabels:(NSArray<NSString *> *)dismissLabels
                dismissOnly:(BOOL)dismissOnly
{
    if(labels.count == 0) return nil;
    NSNumber *dismiss = nil;
    for(NSUInteger index = 0; index < labels.count; index++)
    {
        NSString *label = labels[index];
        // A purchase/install prompt may only be dismissed, even if another button is ordinary.
        if([PGOverlayRules textIsPurchase:label] || [PGOverlayRules textIsInstall:label]) dismissOnly = YES;
        if(dismiss == nil && ![self isUnsafeLabel:label] && [self label:label matchesDismissLabels:dismissLabels])
            dismiss = @(index);
    }
    if(dismissOnly || (labels.count <= 2 && dismiss != nil)) return dismiss;
    NSUInteger preferred = labels.count > 2 ? 1 : labels.count - 1;
    if(![self isUnsafeLabel:labels[preferred]]) return @(preferred);
    if(dismiss != nil) return dismiss;
    for(NSUInteger index = 0; index < labels.count; index++)
        if(![self isUnsafeLabel:labels[index]]) return @(index);
    // No safe fallback exists. Never return the rejected preferred button.
    return nil;
}

@end
