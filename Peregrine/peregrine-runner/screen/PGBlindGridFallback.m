#import "PGBlindGridFallback.h"
#import "PGEventLog.h"
#include <math.h>

const NSInteger PGBlindGridColumns = 3;
const NSInteger PGBlindGridRows = 5;
const NSInteger PGBlindGridZoneCount = 15;
const NSInteger PGBlindGridThumbWidth = 32;
const NSInteger PGBlindGridThumbHeight = 18;

static const NSInteger PGBlindGridZoneStrikeLimit = 2;
static const NSInteger PGBlindGridStaticSceneLimit = 5;
static const NSInteger PGBlindGridPixelChangeThreshold = 14;
static const NSInteger PGBlindGridMeaningfulDeltaPermille = 25;
static const NSInteger PGBlindGridBlackPixelCeiling = 16;
static const NSInteger PGBlindGridBlackScreenPermille = 950;
static const NSUInteger PGBlindGridMaxScenes = 256;

static BOOL PGBlindGridSizeValid(CGSize size)
{
    return isfinite(size.width) && isfinite(size.height) &&
           size.width >= 100.0 && size.height >= 160.0 &&
           size.width < (double)NSIntegerMax / 4.0 &&
           size.height < (double)NSIntegerMax / 4.0;
}

@implementation PGBlindGridFallback
{
    NSMutableDictionary<NSString *, NSMutableSet<NSNumber *> *> *_blockedZones;
    NSMutableDictionary<NSString *, NSMutableDictionary<NSNumber *, NSNumber *> *> *_zoneStrikes;
    NSMutableDictionary<NSString *, NSNumber *> *_staticStrikesByScene;
    NSMutableDictionary<NSString *, NSNumber *> *_cursorByScene;
    NSMutableOrderedSet<NSString *> *_sceneOrder;
    NSString *_pendingSceneKey;
    NSInteger _pendingZone;
    NSData *_pendingBeforeThumb;
    NSInteger _staticSceneStrikes;
}
@synthesize staticSceneStrikes = _staticSceneStrikes;

- (instancetype)init
{
    self = [super init];
    if(self != nil)
    {
        _enabled = [PGBlindGridFallback enabledFromEnvironment:NSProcessInfo.processInfo.environment];
        _blockedZones = [NSMutableDictionary dictionary];
        _zoneStrikes = [NSMutableDictionary dictionary];
        _staticStrikesByScene = [NSMutableDictionary dictionary];
        _cursorByScene = [NSMutableDictionary dictionary];
        _sceneOrder = [NSMutableOrderedSet orderedSet];
        _pendingZone = -1;
    }
    return self;
}

+ (BOOL)enabledFromEnvironment:(NSDictionary<NSString *, NSString *> *)environment
{
    NSString *raw = environment[@"PEREGRINE_BLIND_GRID"] ?: environment[@"TEST_RUNNER_PEREGRINE_BLIND_GRID"];
    if(raw.length == 0) return YES;
    NSString *lower = [[raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] lowercaseString];
    if([lower isEqual:@"off"] || [lower isEqual:@"0"] || [lower isEqual:@"false"] || [lower isEqual:@"no"])
    {
        return NO;
    }
    return YES;
}

+ (NSData *)downsampleGray:(NSData *)gray width:(NSInteger)width height:(NSInteger)height
{
    if(gray == nil || width <= 0 || height <= 0) return nil;
    NSUInteger needed = (NSUInteger)width * (NSUInteger)height;
    if(gray.length < needed) return nil;
    const uint8_t *src = gray.bytes;
    uint8_t out[32 * 18];
    for(NSInteger gy = 0; gy < PGBlindGridThumbHeight; gy++)
    {
        NSInteger y0 = (gy * height) / PGBlindGridThumbHeight;
        NSInteger y1 = MAX(y0 + 1, ((gy + 1) * height) / PGBlindGridThumbHeight);
        for(NSInteger gx = 0; gx < PGBlindGridThumbWidth; gx++)
        {
            NSInteger x0 = (gx * width) / PGBlindGridThumbWidth;
            NSInteger x1 = MAX(x0 + 1, ((gx + 1) * width) / PGBlindGridThumbWidth);
            NSUInteger sum = 0;
            NSUInteger count = 0;
            for(NSInteger y = y0; y < y1; y++)
            {
                const uint8_t *row = src + (NSUInteger)y * (NSUInteger)width;
                for(NSInteger x = x0; x < x1; x++)
                {
                    sum += row[x];
                    count += 1;
                }
            }
            out[gy * PGBlindGridThumbWidth + gx] = count > 0 ? (uint8_t)(sum / count) : 0;
        }
    }
    return [NSData dataWithBytes:out length:sizeof(out)];
}

+ (NSInteger)visualDeltaPermilleBetween:(NSData *)before and:(NSData *)after
{
    NSUInteger count = (NSUInteger)(PGBlindGridThumbWidth * PGBlindGridThumbHeight);
    if(before.length < count || after.length < count) return -1;
    const uint8_t *a = before.bytes;
    const uint8_t *b = after.bytes;
    NSUInteger changed = 0;
    for(NSUInteger i = 0; i < count; i++)
    {
        if(abs((int)a[i] - (int)b[i]) >= PGBlindGridPixelChangeThreshold)
        {
            changed += 1;
        }
    }
    return (NSInteger)((changed * 1000) / count);
}

+ (NSInteger)blackPermilleInThumbnail:(NSData *)thumbnail
{
    NSUInteger count = (NSUInteger)(PGBlindGridThumbWidth * PGBlindGridThumbHeight);
    if(thumbnail.length < count) return -1;
    const uint8_t *bytes = thumbnail.bytes;
    NSUInteger dark = 0;
    for(NSUInteger i = 0; i < count; i++)
    {
        if(bytes[i] <= PGBlindGridBlackPixelCeiling)
        {
            dark += 1;
        }
    }
    return (NSInteger)((dark * 1000) / count);
}

+ (BOOL)shouldActivateForSource:(NSString *)source
                          nodes:(NSArray<PGElementNode *> *)nodes
                  ocrAddedNodes:(NSUInteger)ocrAddedNodes
                     screenSize:(CGSize)screenSize
{
    if(!PGBlindGridSizeValid(screenSize)) return NO;
    if([source isEqual:@"stub"] || [source isEqual:@"snapshot-outside"]) return NO;
    if(ocrAddedNodes > 0) return NO;
    for(PGElementNode *node in [PGElementNode flattenedNodes:nodes ?: @[]])
    {
        if(!node.visible || node.rect.width <= 0 || node.rect.height <= 0) continue;
        if(node.enabled != nil && !node.enabled.boolValue) continue;
        if((node.clickable || node.interactive) && (node.label.length > 0 || node.identifier.length > 0))
        {
            return NO;
        }
    }
    return YES;
}

+ (BOOL)nodeIsHeterogeneousCanvas:(PGElementNode *)node
{
    NSString *type = node.type.lowercaseString ?: @"";
    NSString *rawType = node.rawType.lowercaseString ?: @"";
    NSArray<NSString *> *needles = @[
        @"webview", @"flutterview", @"mtkview", @"eaglview",
        @"skview", @"glkview", @"unityview", @"metalview"
    ];
    for(NSString *needle in needles)
    {
        if([type containsString:needle] || [rawType containsString:needle]) return YES;
    }
    return NO;
}

+ (CGRect)stubHeterogeneousContentRectInNodes:(NSArray<PGElementNode *> *)nodes
                                   screenSize:(CGSize)screenSize
{
    if(!PGBlindGridSizeValid(screenSize) || nodes.count == 0) return CGRectZero;
    double screenArea = screenSize.width * screenSize.height;
    if(screenArea <= 0) return CGRectZero;

    CGRect contentBand = CGRectMake(screenSize.width * 0.08,
                                    screenSize.height * 0.15,
                                    screenSize.width * 0.84,
                                    screenSize.height * 0.70);
    CGRect largestCanvas = CGRectZero;
    double largestArea = 0;
    CGRect largestOpaqueLeaf = CGRectZero;
    double largestOpaqueLeafArea = 0;
    NSUInteger contentSemanticCount = 0;

    for(PGElementNode *node in [PGElementNode flattenedNodes:nodes])
    {
        if(!node.visible || node.rect.width <= 0 || node.rect.height <= 0) continue;
        if(node.enabled != nil && !node.enabled.boolValue) continue;
        CGRect frame = CGRectMake(node.rect.left, node.rect.top, node.rect.width, node.rect.height);
        CGRect inter = CGRectIntersection(frame, contentBand);
        if(CGRectIsNull(inter) || CGRectIsEmpty(inter)) continue;

        if([self nodeIsHeterogeneousCanvas:node])
        {
            double interArea = inter.size.width * inter.size.height;
            if(interArea > largestArea)
            {
                largestArea = interArea;
                largestCanvas = inter;
            }
        }
        else if((node.clickable || node.interactive) && (node.label.length > 0 || node.identifier.length > 0))
        {
            CGPoint center = CGPointMake(CGRectGetMidX(frame), CGRectGetMidY(frame));
            if(CGRectContainsPoint(contentBand, center))
            {
                contentSemanticCount += 1;
            }
        }
        else if(node.children.count == 0 && node.label.length == 0 && node.value.length == 0)
        {
            // Custom-drawn UIView canvas (drawRect:/CoreGraphics/proprietary 2D engine) with no child controls.
            double interArea = inter.size.width * inter.size.height;
            if(interArea > largestOpaqueLeafArea)
            {
                largestOpaqueLeafArea = interArea;
                largestOpaqueLeaf = inter;
            }
        }
    }

    if(largestArea >= screenArea * 0.45 && contentSemanticCount <= 1)
    {
        return largestCanvas;
    }
    if(largestOpaqueLeafArea >= screenArea * 0.45 && contentSemanticCount <= 1)
    {
        return largestOpaqueLeaf;
    }
    return CGRectZero;
}

+ (CGRect)semiBlindContentRectForSource:(NSString *)source
                                  nodes:(NSArray<PGElementNode *> *)nodes
                          ocrAddedNodes:(NSUInteger)ocrAddedNodes
                             screenSize:(CGSize)screenSize
{
    if(!PGBlindGridSizeValid(screenSize)) return CGRectZero;
    if([source isEqual:@"snapshot-outside"]) return CGRectZero;
    if(ocrAddedNodes > 0) return CGRectZero;
    if([source isEqual:@"stub"])
    {
        return [self stubHeterogeneousContentRectInNodes:nodes screenSize:screenSize];
    }
    double screenArea = screenSize.width * screenSize.height;
    if(screenArea <= 0) return CGRectZero;

    // Exclude top 15% navigation chrome and bottom 15% tab/indicator bar.
    CGRect contentBand = CGRectMake(screenSize.width * 0.08,
                                    screenSize.height * 0.15,
                                    screenSize.width * 0.84,
                                    screenSize.height * 0.70);
    CGRect largestOpaque = CGRectZero;
    double largestArea = 0;
    NSUInteger contentSemanticCount = 0;

    for(PGElementNode *node in [PGElementNode flattenedNodes:nodes ?: @[]])
    {
        if(!node.visible || node.rect.width <= 0 || node.rect.height <= 0) continue;
        if(node.enabled != nil && !node.enabled.boolValue) continue;
        CGRect frame = CGRectMake(node.rect.left, node.rect.top, node.rect.width, node.rect.height);
        CGRect inter = CGRectIntersection(frame, contentBand);
        if(CGRectIsNull(inter) || CGRectIsEmpty(inter)) continue;

        NSString *type = node.type.lowercaseString ?: @"";
        BOOL isOpaqueContainer = [type containsString:@"webview"] || [type isEqualToString:@"other"] ||
                                 [type containsString:@"scroll"] || [type isEqualToString:@"image"];
        if(isOpaqueContainer)
        {
            double interArea = inter.size.width * inter.size.height;
            if(interArea > largestArea)
            {
                largestArea = interArea;
                largestOpaque = inter;
            }
        }
        if((node.clickable || node.interactive) && (node.label.length > 0 || node.identifier.length > 0))
        {
            CGPoint center = CGPointMake(CGRectGetMidX(frame), CGRectGetMidY(frame));
            if(CGRectContainsPoint(contentBand, center))
            {
                contentSemanticCount += 1;
            }
        }
    }

    if(largestArea >= screenArea * 0.45 && contentSemanticCount <= 1 &&
       largestOpaque.size.width >= 80.0 && largestOpaque.size.height >= 120.0)
    {
        return largestOpaque;
    }
    return CGRectZero;
}

+ (PGElementRect)rectForZone:(NSInteger)zoneIndex inContentRect:(CGRect)contentRect
{
    if(zoneIndex < 0 || zoneIndex >= PGBlindGridZoneCount ||
       CGRectIsEmpty(contentRect) || CGRectIsNull(contentRect) ||
       !isfinite(contentRect.origin.x) || !isfinite(contentRect.origin.y) ||
       !isfinite(contentRect.size.width) || !isfinite(contentRect.size.height) ||
       contentRect.size.width < 60.0 || contentRect.size.height < 100.0)
    {
        return (PGElementRect){0, 0, 0, 0};
    }
    NSInteger row = zoneIndex / PGBlindGridColumns;
    NSInteger col = zoneIndex % PGBlindGridColumns;
    double cellW = contentRect.size.width / (double)PGBlindGridColumns;
    double cellH = contentRect.size.height / (double)PGBlindGridRows;
    double padX = cellW * 0.15;
    double padY = cellH * 0.15;
    return (PGElementRect){
        (NSInteger)llround(contentRect.origin.x + col * cellW + padX),
        (NSInteger)llround(contentRect.origin.y + row * cellH + padY),
        MAX(20, (NSInteger)llround(cellW - 2.0 * padX)),
        MAX(20, (NSInteger)llround(cellH - 2.0 * padY))
    };
}

+ (PGElementRect)rectForZone:(NSInteger)zoneIndex screenSize:(CGSize)screenSize
{
    if(!PGBlindGridSizeValid(screenSize) || zoneIndex < 0 || zoneIndex >= PGBlindGridZoneCount)
    {
        return (PGElementRect){0, 0, 0, 0};
    }
    // Exclude top status/nav chrome (12%), bottom indicator/tab bar (10%),
    // and left/right edge-swipe bands (8% each).
    CGRect safe = CGRectMake(screenSize.width * 0.08,
                             screenSize.height * 0.12,
                             screenSize.width * 0.84,
                             screenSize.height * 0.78);
    return [self rectForZone:zoneIndex inContentRect:safe];
}

- (BOOL)isZone:(NSInteger)zoneIndex blockedForScene:(NSString *)sceneKey
{
    NSString *key = sceneKey.length > 0 ? sceneKey : @"canvas";
    return [_blockedZones[key] containsObject:@(zoneIndex)];
}

- (void)touchSceneKey:(NSString *)key
{
    if(key.length == 0) return;
    [_sceneOrder removeObject:key];
    [_sceneOrder addObject:key];
    while(_sceneOrder.count > PGBlindGridMaxScenes)
    {
        NSString *evicted = _sceneOrder.firstObject;
        [_sceneOrder removeObjectAtIndex:0];
        [_blockedZones removeObjectForKey:evicted];
        [_zoneStrikes removeObjectForKey:evicted];
        [_staticStrikesByScene removeObjectForKey:evicted];
        [_cursorByScene removeObjectForKey:evicted];
    }
}

- (void)blockZone:(NSInteger)zoneIndex forScene:(NSString *)sceneKey reason:(NSString *)reason
{
    NSString *key = sceneKey.length > 0 ? sceneKey : @"canvas";
    [self touchSceneKey:key];
    NSMutableSet<NSNumber *> *blocked = _blockedZones[key];
    if(blocked == nil)
    {
        blocked = [NSMutableSet set];
        _blockedZones[key] = blocked;
    }
    if([blocked containsObject:@(zoneIndex)]) return;
    [blocked addObject:@(zoneIndex)];
    [self.eventLog recordEventType:@"blind_grid_zone_blocked" fields:@{
        @"scene": key,
        @"zone": @(zoneIndex),
        @"reason": reason ?: @"no_progress",
        @"blocked_count": @(blocked.count)
    }];
}

- (PGOperate *)proposeOperateForSceneKey:(NSString *)sceneKey
                                   nodes:(NSArray<PGElementNode *> *)nodes
                           ocrAddedNodes:(NSUInteger)ocrAddedNodes
                                  source:(NSString *)source
                              screenSize:(CGSize)screenSize
                                    gray:(NSData *)gray
                               pixelSize:(CGSize)pixelSize
{
    if(!self.enabled) return nil;
    NSString *key = sceneKey.length > 0 ? sceneKey : @"canvas";
    NSInteger sceneStaticStrikes = _staticStrikesByScene[key].integerValue;
    _staticSceneStrikes = sceneStaticStrikes;
    if(sceneStaticStrikes >= PGBlindGridStaticSceneLimit) return nil;
    NSArray<PGElementNode *> *pointNodes = nodes;
    if([source isEqualToString:@"screenshot"] && pixelSize.width > 1 && pixelSize.height > 1 &&
       screenSize.width > 1 && screenSize.height > 1 &&
       (fabs(pixelSize.width - screenSize.width) > 1.0 || fabs(pixelSize.height - screenSize.height) > 1.0))
    {
        CGFloat sx = screenSize.width / pixelSize.width;
        CGFloat sy = screenSize.height / pixelSize.height;
        NSMutableArray<PGElementNode *> *scaled = [NSMutableArray arrayWithCapacity:nodes.count];
        for(PGElementNode *n in [PGElementNode flattenedNodes:nodes])
        {
            PGElementNode *c = [PGElementNode new];
            c.type = n.type; c.rawType = n.rawType; c.label = n.label; c.identifier = n.identifier;
            c.visible = n.visible; c.enabled = n.enabled;
            c.clickable = n.clickable; c.interactive = n.interactive;
            c.rect = (PGElementRect){
                (NSInteger)llround(n.rect.left * sx), (NSInteger)llround(n.rect.top * sy),
                n.rect.width > 0 ? MAX(1, (NSInteger)llround(n.rect.width * sx)) : 0,
                n.rect.height > 0 ? MAX(1, (NSInteger)llround(n.rect.height * sy)) : 0
            };
            [scaled addObject:c];
        }
        pointNodes = scaled;
    }
    BOOL fullBlind = [PGBlindGridFallback shouldActivateForSource:source nodes:pointNodes ocrAddedNodes:ocrAddedNodes screenSize:screenSize];
    CGRect semiBlindRect = fullBlind ? CGRectZero : [PGBlindGridFallback semiBlindContentRectForSource:source nodes:pointNodes ocrAddedNodes:ocrAddedNodes screenSize:screenSize];
    if(!fullBlind && CGRectIsEmpty(semiBlindRect))
    {
        return nil;
    }
    [self touchSceneKey:key];
    NSInteger start = _cursorByScene[key] ? _cursorByScene[key].integerValue : 0;
    NSInteger chosen = -1;
    // Prefer central zones before edges by scanning in a balanced permutation.
    static const NSInteger order[15] = {7, 4, 10, 6, 8, 3, 5, 9, 11, 1, 13, 0, 2, 12, 14};
    for(NSInteger offset = 0; offset < PGBlindGridZoneCount; offset++)
    {
        NSInteger zone = order[(start + offset) % PGBlindGridZoneCount];
        if([self isZone:zone blockedForScene:key]) continue;
        chosen = zone;
        _cursorByScene[key] = @((start + offset + 1) % PGBlindGridZoneCount);
        break;
    }
    if(chosen < 0) return nil;

    PGElementRect rect = fullBlind
        ? [PGBlindGridFallback rectForZone:chosen screenSize:screenSize]
        : [PGBlindGridFallback rectForZone:chosen inContentRect:semiBlindRect];
    if(rect.width <= 0 || rect.height <= 0) return nil;

    _pendingSceneKey = [key copy];
    _pendingZone = chosen;
    _pendingBeforeThumb = [PGBlindGridFallback downsampleGray:gray
                                                        width:(NSInteger)pixelSize.width
                                                       height:(NSInteger)pixelSize.height];

    PGOperate *operate = [[PGOperate alloc] init];
    operate.act = @"CLICK";
    operate.name = @"blind-grid";
    operate.rect = rect;
    operate.actionID = [NSString stringWithFormat:@"blind_grid:%@:%ld", key, (long)chosen];
    operate.text = @"";
    [self.eventLog recordEventType:@"blind_grid_action" fields:@{
        @"scene": key,
        @"zone": @(chosen),
        @"static_strikes": @(_staticSceneStrikes)
    }];
    return operate;
}

- (void)verifyOutcomeForeground:(BOOL)foreground
                        outside:(BOOL)outside
                   specialScene:(BOOL)specialScene
                      afterGray:(NSData *)afterGray
                      pixelSize:(CGSize)pixelSize
{
    if(_pendingZone < 0 || _pendingSceneKey.length == 0) return;
    NSString *sceneKey = _pendingSceneKey;
    NSInteger zone = _pendingZone;
    NSData *beforeThumb = _pendingBeforeThumb;
    _pendingSceneKey = nil;
    _pendingZone = -1;
    _pendingBeforeThumb = nil;

    if(!foreground || outside || specialScene)
    {
        NSString *reason = outside ? @"outside" : (specialScene ? @"special_scene" : @"background");
        [self blockZone:zone forScene:sceneKey reason:reason];
        return;
    }

    if(beforeThumb != nil && afterGray == nil)
    {
        // Transitioned off pixel/canvas onto a native AX/Stub screen (no screenshot taken): treat as progress.
        _staticStrikesByScene[sceneKey] = @0;
        _staticSceneStrikes = 0;
        _zoneStrikes[sceneKey][@(zone)] = @0;
        return;
    }

    NSData *afterThumb = [PGBlindGridFallback downsampleGray:afterGray
                                                       width:(NSInteger)pixelSize.width
                                                      height:(NSInteger)pixelSize.height];
    if(beforeThumb == nil || afterThumb == nil) return;
    NSInteger delta = [PGBlindGridFallback visualDeltaPermilleBetween:beforeThumb and:afterThumb];
    NSInteger black = [PGBlindGridFallback blackPermilleInThumbnail:afterThumb];
    BOOL progressed = delta >= PGBlindGridMeaningfulDeltaPermille &&
                      (black < 0 || black < PGBlindGridBlackScreenPermille);
    if(progressed)
    {
        _staticStrikesByScene[sceneKey] = @0;
        _staticSceneStrikes = 0;
        _zoneStrikes[sceneKey][@(zone)] = @0;
        return;
    }

    NSInteger nextSceneStrikes = _staticStrikesByScene[sceneKey].integerValue + 1;
    _staticStrikesByScene[sceneKey] = @(nextSceneStrikes);
    _staticSceneStrikes = nextSceneStrikes;
    NSMutableDictionary<NSNumber *, NSNumber *> *strikes = _zoneStrikes[sceneKey];
    if(strikes == nil)
    {
        strikes = [NSMutableDictionary dictionary];
        _zoneStrikes[sceneKey] = strikes;
    }
    NSInteger count = strikes[@(zone)].integerValue + 1;
    strikes[@(zone)] = @(count);
    if(count >= PGBlindGridZoneStrikeLimit)
    {
        [self blockZone:zone forScene:sceneKey reason:@"no_progress"];
    }
}

- (void)reset
{
    [_blockedZones removeAllObjects];
    [_zoneStrikes removeAllObjects];
    [_staticStrikesByScene removeAllObjects];
    [_cursorByScene removeAllObjects];
    [_sceneOrder removeAllObjects];
    _pendingSceneKey = nil;
    _pendingZone = -1;
    _pendingBeforeThumb = nil;
    _staticSceneStrikes = 0;
}

@end
