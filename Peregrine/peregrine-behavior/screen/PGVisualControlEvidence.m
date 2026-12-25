#import "PGVisualControlEvidence.h"
#import "PGVisibilityEvidence.h"
#import "PGHitTestEvidence.h"
#import "PGOverlayRules.h"
#import <math.h>

@implementation PGVisualControlEvidence

+ (NSInteger)dominantValue:(NSArray<NSNumber *> *)values minimum:(NSUInteger)minimum
{
    NSInteger best = -1;
    NSUInteger bestCount = 0;
    // A sliding tolerance avoids a bin boundary splitting one flat color.
    for(NSNumber *candidate in values)
    {
        NSUInteger count = 0;
        for(NSNumber *sample in values) if(labs(sample.integerValue - candidate.integerValue) <= 8) count++;
        if(count > bestCount) { bestCount = count; best = candidate.integerValue; }
    }
    return bestCount >= minimum ? best : -1;
}

+ (BOOL)filledRect:(PGElementRect)rect gray:(NSData *)gray width:(NSInteger)width height:(NSInteger)height screen:(CGSize)screen
{
    double sx = width / screen.width, sy = height / screen.height;
    double left = rect.left * sx, top = rect.top * sy;
    double w = rect.width * sx, h = rect.height * sy;
    // Both axes must agree; an old frame or a rotated image is not evidence.
    if(fabs(sx - sy) > MAX(sx, sy) * 0.03) return NO;
    double marginX = 3 * sx, marginY = 3 * sy;
    if(left - marginX < 0 || top - marginY < 0 || left + w + marginX >= width || top + h + marginY >= height) return NO;
    const uint8_t *bytes = gray.bytes;
    NSMutableArray<NSNumber *> *inside = [NSMutableArray array];
    NSMutableArray<NSNumber *> *outside = [NSMutableArray array];
    for(NSInteger y = 1; y <= 5; y++)
        for(NSInteger x = 1; x <= 5; x++)
            [inside addObject:@(bytes[(NSInteger)(top + h * y / 6.0) * width + (NSInteger)(left + w * x / 6.0)])];
    for(NSInteger index = 1; index <= 3; index++)
    {
        NSInteger x = (NSInteger)(left + w * index / 4.0), y = (NSInteger)(top + h * index / 4.0);
        [outside addObject:@(bytes[(NSInteger)(top - marginY) * width + x])];
        [outside addObject:@(bytes[(NSInteger)(top + h + marginY) * width + x])];
        [outside addObject:@(bytes[y * width + (NSInteger)(left - marginX)])];
        [outside addObject:@(bytes[y * width + (NSInteger)(left + w + marginX)])];
    }
    NSInteger fill = [self dominantValue:inside minimum:17];
    NSInteger surround = [self dominantValue:outside minimum:9];
    return fill >= 0 && surround >= 0 && labs(fill - surround) >= 24;
}

+ (BOOL)capsuleFilledAroundRect:(PGElementRect)rect gray:(NSData *)gray width:(NSInteger)width height:(NSInteger)height screen:(CGSize)screen
{
    PGElementRect outer = {rect.left - 12, rect.top - 10, rect.width + 24, rect.height + 20};
    if(outer.left < 4 || outer.top < 4 || outer.left + outer.width + 4 > (NSInteger)screen.width ||
       outer.top + outer.height + 4 > (NSInteger)screen.height) return NO;
    if(outer.height < 36 || outer.height > 96 || outer.width < outer.height * 1.5) return NO;
    if(outer.width * (double)outer.height > screen.width * screen.height * 0.15) return NO;
    if(![self filledRect:outer gray:gray width:width height:height screen:screen]) return NO;
    // Confirm the pixels immediately outside the tight text box share the
    // outer capsule's fill rather than the surrounding page background.
    double sx = width / screen.width, sy = height / screen.height;
    double left = rect.left * sx, top = rect.top * sy, w = rect.width * sx, h = rect.height * sy;
    double padX = 5 * sx, padY = 5 * sy;
    if(left - padX < 0 || top - padY < 0 || left + w + padX >= width || top + h + padY >= height) return NO;
    const uint8_t *bytes = gray.bytes;
    NSMutableArray<NSNumber *> *halo = [NSMutableArray array];
    for(NSInteger i = 1; i <= 3; i++)
    {
        NSInteger x = (NSInteger)(left + w * i / 4.0), y = (NSInteger)(top + h * i / 4.0);
        [halo addObject:@(bytes[(NSInteger)(top - padY) * width + x])];
        [halo addObject:@(bytes[(NSInteger)(top + h + padY) * width + x])];
        [halo addObject:@(bytes[y * width + (NSInteger)(left - padX)])];
        [halo addObject:@(bytes[y * width + (NSInteger)(left + w + padX)])];
    }
    NSInteger haloFill = [self dominantValue:halo minimum:9];
    if(haloFill < 0) return NO;
    double oLeft = outer.left * sx, oTop = outer.top * sy, oW = outer.width * sx, oH = outer.height * sy;
    double mX = 3 * sx, mY = 3 * sy;
    NSMutableArray<NSNumber *> *outside = [NSMutableArray array];
    for(NSInteger i = 1; i <= 3; i++)
    {
        NSInteger x = (NSInteger)(oLeft + oW * i / 4.0), y = (NSInteger)(oTop + oH * i / 4.0);
        [outside addObject:@(bytes[(NSInteger)(oTop - mY) * width + x])];
        [outside addObject:@(bytes[(NSInteger)(oTop + oH + mY) * width + x])];
        [outside addObject:@(bytes[y * width + (NSInteger)(oLeft - mX)])];
        [outside addObject:@(bytes[y * width + (NSInteger)(oLeft + oW + mX)])];
    }
    NSInteger surround = [self dominantValue:outside minimum:9];
    return surround >= 0 && labs(haloFill - surround) >= 24;
}

+ (NSArray<PGElementNode *> *)nodes:(NSArray<PGElementNode *> *)nodes gray:(NSData *)gray width:(NSInteger)width height:(NSInteger)height screenSize:(CGSize)screenSize promoted:(NSUInteger *)promoted
{
    if(promoted != NULL) *promoted = 0;
    if(width <= 0 || height <= 0 || screenSize.width < 2 || screenSize.height < 2 ||
       !isfinite(screenSize.width) || !isfinite(screenSize.height) ||
       (NSUInteger)height > NSUIntegerMax / (NSUInteger)width || gray.length < (NSUInteger)width * (NSUInteger)height) return nodes;
    NSMutableArray *result = [NSMutableArray arrayWithCapacity:nodes.count];
    NSUInteger count = 0;
    for(PGElementNode *node in nodes)
    {
        PGElementRect r = node.rect;
        NSString *text = [NSString stringWithFormat:@"%@ %@ %@", node.label ?: @"", node.value ?: @"", node.identifier ?: @""];
        // These classifiers deliberately limit phrase length. Adding an
        // unrelated accessibility identifier must not disable that protection.
        BOOL protectedPhrase = NO;
        for(NSString *field in @[node.label ?: @"", node.value ?: @"", node.identifier ?: @""])
            if([PGOverlayRules textIsInstall:field] || [PGOverlayRules textIsGiveUp:field]) protectedPhrase = YES;
        BOOL baseEligible = [PGVisibilityEvidence denialForNode:node]==nil && (node.hitTest == nil || ([node.hitTest isKindOfClass:PGHitTestEvidence.class] &&
            [node.hitTest matchesGeometry:node.geometry] && node.hitTest.reachable)) &&
            (node.enabled == nil || node.enabled.boolValue) && node.visible && !node.clickable && !node.interactive && [node.type isEqual:@"StaticText"] &&
            node.label.length > 0 && node.label.length <= 80 &&
            ![PGOverlayRules textIsPurchase:text] && ![PGOverlayRules textHasPrice:text] &&
            ![PGOverlayRules textIsDestructive:text] && !protectedPhrase;
        BOOL directFill = baseEligible && r.width >= 44 && r.height >= 28 && r.height <= 96 &&
            r.width >= r.height * 1.5 && r.width * (double)r.height <= screenSize.width * screenSize.height * 0.15 &&
            [self filledRect:r gray:gray width:width height:height screen:screenSize];
        BOOL capsuleFill = !directFill && baseEligible && r.width >= 36 && r.height >= 18 && r.height < 28 &&
            [self capsuleFilledAroundRect:r gray:gray width:width height:height screen:screenSize];
        if(!directFill && !capsuleFill)
        {
            [result addObject:node];
            continue;
        }
        PGElementNode *control = [PGElementNode new];
        control.type = node.type; control.rect = node.rect; control.geometry = node.geometry; control.hitTest = node.hitTest; control.identifier = node.identifier;
        control.visibility = node.visibility; control.ownership = node.ownership;
        control.label = node.label; control.value = node.value; control.controller = node.controller;
        control.path = node.path; control.visible = node.visible; control.scrollable = node.scrollable;
        control.enabled = node.enabled; control.sheet = node.sheet; control.children = node.children;
        control.clickable = YES; control.interactive = YES;
        [result addObject:control];
        count++;
    }
    if(promoted != NULL) *promoted = count;
    return result;
}
@end
