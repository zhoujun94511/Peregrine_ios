#import "PGCommandPlayer.h"

@implementation PGCommandPlayer

+ (PGGesture *)gestureForOperate:(PGOperate *)operate
                          inNodes:(NSArray<PGElementNode *> *)nodes
                           screen:(CGSize)screen
{
    return [self gestureForOperate:operate inNodes:nodes screen:screen protectedScene:NO];
}

+ (PGGesture *)gestureForOperate:(PGOperate *)operate
                          inNodes:(NSArray<PGElementNode *> *)nodes
                           screen:(CGSize)screen
                   protectedScene:(BOOL)protectedScene
{
    PGOperate *resolved = [self resolvedOperate:operate inNodes:nodes];
    if(resolved == nil)
    {
        PGGesture *miss = [[PGGesture alloc] init];
        miss.kind = PGGestureKindNone;
        miss.unresolved = operate.exactTarget || operate.queryIdentifier.length > 0 || operate.queryText.length > 0;
        return miss;
    }
    NSString *act = resolved.act.uppercaseString ?: @"";
    if([act isEqualToString:@"SCHEMA"])
    {
        PGGesture *gesture = [[PGGesture alloc] init];
        gesture.kind = PGGestureKindNone;
        return gesture;
    }
    if([act isEqualToString:@"FORCE_BACK"])
    {
        PGGesture *gesture = [[PGGesture alloc] init];
        gesture.kind = PGGestureKindForceBack;
        return gesture;
    }
    if([act isEqualToString:@"LONG_PRESS"])
    {
        PGGesture *gesture = [self tapGestureForRect:[self pointInRect:resolved.rect preferRandom:NO]];
        gesture.duration = resolved.waitTime > 0 ? resolved.waitTime / 1000.0 : 1.0;
        return gesture;
    }
    if([act isEqualToString:@"DOUBLE_TAP"])
    {
        PGGesture *gesture = [self tapGestureForRect:[self pointInRect:resolved.rect preferRandom:YES]];
        gesture.kind = PGGestureKindDoubleTap;
        return gesture;
    }
    if([act isEqualToString:@"PINCH_OUT"] || [act isEqualToString:@"PINCH_IN"])
    {
        PGGesture *gesture = [[PGGesture alloc] init];
        gesture.kind = PGGestureKindPinch;
        gesture.scale = [act isEqualToString:@"PINCH_OUT"] ? 2.0 : 0.5;
        return gesture;
    }
    if([act isEqualToString:@"DRAG"])
    {
        return [self dragGestureForOperate:resolved];
    }
    if([act hasPrefix:@"SWIPE_"] || [act isEqualToString:@"SWIPE"])
    {
        if(resolved.path.count < 2 && (resolved.rect.width <= 0 || resolved.rect.height <= 0))
        {
            resolved.rect = (PGElementRect){0, 0, (NSInteger)screen.width, (NSInteger)screen.height};
        }
        return [self swipeGestureForAct:act operate:resolved];
    }
    if([act isEqualToString:@"TYPE"])
    {
        PGGesture *gesture = [self tapGestureForRect:[self pointInRect:resolved.rect preferRandom:NO]];
        gesture.kind = PGGestureKindType;
        gesture.text = resolved.clearOnly ? @"" : (resolved.text.length > 0 ? resolved.text : @"peregrine");
        return gesture;
    }
    if([act isEqualToString:@"CLICK"] || [act isEqualToString:@"CLICK_ID"] || [act isEqualToString:@"CLICK_TEXT"])
    {
        NSString *nodeType = resolved.sourceNodeType.length > 0 ? resolved.sourceNodeType : resolved.name;
        NSString *nodeTypeLower = (nodeType ?: @"").lowercaseString;
        BOOL exactCenter = protectedScene || [nodeTypeLower hasPrefix:@"ocr-"] || [(resolved.name ?: @"").lowercaseString hasPrefix:@"ocr-"];
        PGElementRect point = [self pointInRect:resolved.rect preferRandom:!exactCenter];
        if(!protectedScene && ([nodeTypeLower containsString:@"stepper"] || [nodeTypeLower containsString:@"segmented"]) &&
           resolved.rect.width >= 20 && resolved.rect.height > 0)
        {
            // Avoid the inactive center divider on UIStepper ([ - | + ]) and
            // 2-segment UISegmentedControl by targeting the 75% horizontal offset.
            point = (PGElementRect){
                resolved.rect.left + (NSInteger)llround(resolved.rect.width * 0.75),
                resolved.rect.top + resolved.rect.height / 2,
                1, 1
            };
        }
        if(!protectedScene && [self pointIsStatusBar:point])
        {
            PGGesture *skipped = [[PGGesture alloc] init];
            skipped.kind = PGGestureKindNone;
            return skipped;
        }
        if(point.width > 0 && point.height > 0)
        {
            // A gesture point and the source control bounds are different
            // evidence. Do not overwrite the shared action before action_end,
            // timeout reporting and model feedback read it.
            PGGesture *gesture = [PGGesture gestureForOperate:resolved];
            gesture.kind = PGGestureKindTap;
            gesture.start = point;
            gesture.end = point;
            return gesture;
        }
    }
    return [PGGesture gestureForOperate:resolved];
}

+ (PGOperate *)resolvedOperate:(PGOperate *)operate inNodes:(NSArray<PGElementNode *> *)nodes
{
    if(operate.exactTarget)
    {
        NSMutableArray<PGElementNode *> *matches = [NSMutableArray array];
        NSString *expectedType = operate.sourceNodeType.length > 0 ? operate.sourceNodeType : operate.name;
        for(PGElementNode *node in [PGElementNode flattenedNodes:nodes])
        {
            if(!node.visible || !(node.clickable || node.interactive) || ![node.type isEqual:expectedType]) continue;
            if(operate.queryIdentifier.length > 0 && ![node.identifier isEqual:operate.queryIdentifier]) continue;
            if(operate.queryText.length > 0 && ![node.label isEqual:operate.queryText]) continue;
            PGElementRect a = node.rect, b = operate.rect;
            if(a.left == b.left && a.top == b.top && a.width == b.width && a.height == b.height) [matches addObject:node];
        }
        return matches.count == 1 ? operate : nil;
    }
    if(operate.queryIdentifier.length == 0 && operate.queryText.length == 0)
    {
        return operate;
    }
    PGElementNode *node = [PGElementNode nodeInNodes:nodes matchingIdentifier:operate.queryIdentifier text:operate.queryText];
    if(node == nil)
    {
        return nil;
    }
    PGOperate *resolved = [PGOperate clickOnNode:node];
    resolved.act = operate.act.length > 0 ? operate.act : @"CLICK";
    if([resolved.act caseInsensitiveCompare:@"CLICK_ID"] == NSOrderedSame || [resolved.act caseInsensitiveCompare:@"CLICK_TEXT"] == NSOrderedSame)
    {
        resolved.act = @"CLICK";
    }
    resolved.rect = [self pointInRect:node.rect preferRandom:YES];
    resolved.text = operate.text;
    return resolved;
}

+ (PGElementRect)pointInRect:(PGElementRect)rect preferRandom:(BOOL)preferRandom
{
    if(rect.width <= 0 || rect.height <= 0)
    {
        return rect;
    }
    BOOL randomPoint = preferRandom && rect.width >= 8 && rect.height >= 8 && (double)arc4random_uniform(1000) / 1000.0 >= 0.3;
    NSInteger x = rect.left + rect.width / 2;
    NSInteger y = rect.top + rect.height / 2;
    if(randomPoint)
    {
        // Keep random taps inside the central 50% core so rounded corners and
        // transparent padding around anonymous/visual controls are not missed.
        NSInteger insetX = rect.width / 4;
        NSInteger insetY = rect.height / 4;
        NSInteger spanX = MAX(rect.width - insetX * 2, 1);
        NSInteger spanY = MAX(rect.height - insetY * 2, 1);
        x = rect.left + insetX + (NSInteger)arc4random_uniform((uint32_t)spanX);
        y = rect.top + insetY + (NSInteger)arc4random_uniform((uint32_t)spanY);
    }
    return (PGElementRect){x, y, 1, 1};
}

+ (BOOL)pointIsStatusBar:(PGElementRect)point
{
    // Guard the modern notch / Dynamic Island status-bar strip (<= 44pt) while
    // preserving top-left navigation back controls (left <= 60).
    double unit = (double)arc4random_uniform(1000) / 1000.0;
    return point.left > 60 && point.top <= 44 && unit < 0.85;
}

+ (PGGesture *)tapGestureForRect:(PGElementRect)point
{
    PGGesture *gesture = [[PGGesture alloc] init];
    gesture.kind = PGGestureKindTap;
    gesture.start = point;
    gesture.end = point;
    gesture.duration = 0.05;
    return gesture;
}

+ (PGGesture *)dragGestureForOperate:(PGOperate *)operate
{
    PGGesture *gesture = [[PGGesture alloc] init];
    NSDictionary *first = [operate.path.firstObject isKindOfClass:[NSDictionary class]] ? operate.path.firstObject : nil;
    NSDictionary *last = [operate.path.lastObject isKindOfClass:[NSDictionary class]] ? operate.path.lastObject : nil;
    if(operate.path.count < 2 || first == nil || last == nil)
    {
        gesture.kind = PGGestureKindNone;
        return gesture;
    }
    gesture.kind = PGGestureKindDrag;
    gesture.start = (PGElementRect){(NSInteger)[first[@"x"] doubleValue], (NSInteger)[first[@"y"] doubleValue], 1, 1};
    gesture.end = (PGElementRect){(NSInteger)[last[@"x"] doubleValue], (NSInteger)[last[@"y"] doubleValue], 1, 1};
    gesture.duration = operate.waitTime > 0 ? operate.waitTime / 1000.0 : 0.8;
    return gesture;
}

+ (PGGesture *)swipeGestureForAct:(NSString *)act operate:(PGOperate *)operate
{
    PGGesture *gesture = [[PGGesture alloc] init];
    if(operate.path.count >= 2)
    {
        gesture.kind = PGGestureKindPath;
        NSMutableArray<NSValue *> *points = [NSMutableArray array];
        for(id item in operate.path)
        {
            if(![item isKindOfClass:[NSDictionary class]])
            {
                continue;
            }
            CGPoint point = CGPointMake([item[@"x"] doubleValue], [item[@"y"] doubleValue]);
            [points addObject:[NSValue valueWithBytes:&point objCType:@encode(CGPoint)]];
        }
        gesture.points = points;
        gesture.duration = operate.waitTime > 0 ? operate.waitTime / 1000.0 : 0.3;
        return gesture;
    }
    PGElementRect rect = operate.rect;
    if([act isEqualToString:@"SWIPE"] && rect.width > 0 && rect.height > 0)
    {
        gesture.kind = PGGestureKindSwipe;
        gesture.start = (PGElementRect){rect.left, rect.top, 1, 1};
        gesture.end = (PGElementRect){rect.left + rect.width, rect.top + rect.height, 1, 1};
        return gesture;
    }
    NSInteger centerX = rect.left + MAX(rect.width, 1) / 2;
    NSInteger centerY = rect.top + MAX(rect.height, 1) / 2;
    NSInteger dx = MAX((NSInteger)(rect.width * 0.3), 40);
    NSInteger dy = MAX((NSInteger)(rect.height * 0.25), 40);
    gesture.kind = PGGestureKindSwipe;
    gesture.start = (PGElementRect){centerX, centerY, 1, 1};
    gesture.end = gesture.start;
    if([act isEqualToString:@"SWIPE_LEFT"])
    {
        gesture.start = (PGElementRect){centerX + dx, centerY, 1, 1};
        gesture.end = (PGElementRect){centerX - dx, centerY, 1, 1};
    }
    else if([act isEqualToString:@"SWIPE_RIGHT"])
    {
        gesture.start = (PGElementRect){centerX - dx, centerY, 1, 1};
        gesture.end = (PGElementRect){centerX + dx, centerY, 1, 1};
    }
    else if([act isEqualToString:@"SWIPE_UP"])
    {
        gesture.start = (PGElementRect){centerX, centerY + dy, 1, 1};
        gesture.end = (PGElementRect){centerX, centerY - dy, 1, 1};
    }
    else
    {
        gesture.start = (PGElementRect){centerX, centerY - dy, 1, 1};
        gesture.end = (PGElementRect){centerX, centerY + dy, 1, 1};
    }
    return gesture;
}

@end
