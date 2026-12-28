#import "PGVisualIconDetector.h"
#import "PGScreenOCR.h"
#import "PGVisibilityEvidence.h"
#import <Vision/Vision.h>
#import <CoreML/CoreML.h>
#if TARGET_OS_IPHONE
#import <UIKit/UIKit.h>
#endif
#include <math.h>

static const NSUInteger PGVisualIconCacheCapacity = 32;
static const double PGVisualIconIoUDedupThreshold = 0.40;
static const NSUInteger PGVisualIconDefaultMaxDetections = 24;
static const NSUInteger PGVisualIconDefaultCooldownSteps = 2;
static const NSUInteger PGVisualIconDefaultIdleUnloadSteps = 64;

static PGVisualIconDetector *PGSharedAdCloseDetector = nil;

static NSSet<NSString *> *PGVisualBlockedSafetyClasses(void)
{
    static NSSet<NSString *> *classes = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        classes = [NSSet setWithArray:@[
            @"ad_badge", @"purchase_cta", @"destructive_icon"
        ]];
    });
    return classes;
}

static NSSet<NSString *> *PGVisualActionableIconClasses(void)
{
    static NSSet<NSString *> *classes = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        classes = [NSSet setWithArray:@[
            // V1 navigation & icon classes
            @"close_icon", @"skip_icon", @"back_icon",
            @"icon_button", @"play_pause", @"more_menu",
            // V2 general interaction classes (popup_modal / text_input / safety classes intentionally excluded)
            @"button_text", @"tab_item", @"list_card", @"toggle_switch"
        ]];
    });
    return classes;
}

static NSSet<NSString *> *PGVisualAdCloseClasses(void)
{
    static NSSet<NSString *> *classes = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        classes = [NSSet setWithArray:@[@"close_icon", @"skip_icon"]];
    });
    return classes;
}

static NSSet<NSString *> *PGVisualPriorityClasses(void)
{
    static NSSet<NSString *> *classes = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        // Safety, escape, and navigation classes must never be truncated by generic maxDetections
        // on dense game/feed screens, and are placed ahead of generic classes so IoU dedup prefers them.
        classes = [NSSet setWithArray:@[
            @"close_icon", @"skip_icon", @"ad_badge",
            @"purchase_cta", @"destructive_icon",
            @"back_icon", @"play_pause", @"more_menu"
        ]];
    });
    return classes;
}

static NSString *PGVisualDisplayLabelForClass(NSString *cls)
{
    if([cls isEqualToString:@"close_icon"]) return @"Close";
    if([cls isEqualToString:@"skip_icon"]) return @"Skip";
    if([cls isEqualToString:@"back_icon"]) return @"Back";
    if([cls isEqualToString:@"play_pause"]) return @"Play";
    if([cls isEqualToString:@"more_menu"]) return @"More";
    if([cls isEqualToString:@"tab_item"]) return @"Tab";
    if([cls isEqualToString:@"toggle_switch"]) return @"Switch";
    if([cls isEqualToString:@"button_text"]) return @"Button";
    if([cls isEqualToString:@"list_card"]) return @"Card";
    return @"Icon";
}

static NSString *PGVisualNodeTypeForClass(NSString *cls)
{
    // Preserve V2 semantic widget types so Behavior (PGModel / PGActionFilter /
    // PGExplorationState) applies list-cell pagination, switch value tracking,
    // and tab/menu priority instead of flattening every detection to Button.
    if([cls isEqualToString:@"list_card"]) return @"Cell";
    if([cls isEqualToString:@"toggle_switch"]) return @"Switch";
    if([cls isEqualToString:@"tab_item"]) return @"Tab";
    return @"Button";
}

// Adaptive Letterbox helpers for landscape, foldable (e.g. square/4:3), and iPad screens.
// Centered gray padding (RGB 114/255) preserves aspect ratio without squashing icons.
// Because padding is symmetric on both axes, normalized un-letterboxing is identical in
// Vision's bottom-left origin and UIKit's top-left origin.
static BOOL PGVisualShouldUseLetterbox(CGSize srcSize, CGSize modelInputSize, BOOL modelRequiresLetterbox)
{
    if(srcSize.width <= 0.0 || srcSize.height <= 0.0 || modelInputSize.width <= 0.0 || modelInputSize.height <= 0.0)
    {
        return NO;
    }
    if(modelRequiresLetterbox) return YES;
    double srcAspect = (double)srcSize.width / (double)srcSize.height;
    double dstAspect = (double)modelInputSize.width / (double)modelInputSize.height;
    double ratio = MAX(srcAspect / dstAspect, dstAspect / srcAspect);
    return ratio > 1.35;
}

static CGImageRef PGVisualCreateLetterboxedCGImage(CGImageRef srcImage, CGSize modelInputSize)
{
    if(srcImage == NULL) return NULL;
    size_t dstW = (size_t)llround(MAX(1.0, modelInputSize.width));
    size_t dstH = (size_t)llround(MAX(1.0, modelInputSize.height));
    double srcW = (double)CGImageGetWidth(srcImage);
    double srcH = (double)CGImageGetHeight(srcImage);
    if(srcW <= 0.0 || srcH <= 0.0) return NULL;

    double scale = MIN((double)dstW / srcW, (double)dstH / srcH);
    double drawW = srcW * scale;
    double drawH = srcH * scale;
    double padX = ((double)dstW - drawW) * 0.5;
    double padY = ((double)dstH - drawH) * 0.5;

    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    if(cs == NULL) return NULL;
    CGContextRef ctx = CGBitmapContextCreate(NULL, dstW, dstH, 8, dstW * 4, cs,
                                             kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(cs);
    if(ctx == NULL) return NULL;

    CGFloat gray = 114.0 / 255.0;
    CGContextSetRGBFillColor(ctx, gray, gray, gray, 1.0);
    CGContextFillRect(ctx, CGRectMake(0.0, 0.0, (CGFloat)dstW, (CGFloat)dstH));
    CGContextSetInterpolationQuality(ctx, kCGInterpolationMedium);
    CGContextDrawImage(ctx, CGRectMake((CGFloat)padX, (CGFloat)padY, (CGFloat)drawW, (CGFloat)drawH), srcImage);
    CGImageRef outImg = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    return outImg;
}

static CGRect PGVisualUnletterboxNormalizedRect(CGRect box, CGSize srcSize, CGSize modelInputSize)
{
    double srcW = (double)srcSize.width;
    double srcH = (double)srcSize.height;
    double dstW = (double)modelInputSize.width;
    double dstH = (double)modelInputSize.height;
    if(srcW <= 0.0 || srcH <= 0.0 || dstW <= 0.0 || dstH <= 0.0) return box;

    double scale = MIN(dstW / srcW, dstH / srcH);
    double spanW = (srcW * scale) / dstW;
    double spanH = (srcH * scale) / dstH;
    if(spanW <= 1e-6 || spanH <= 1e-6) return box;
    double padX = (1.0 - spanW) * 0.5;
    double padY = (1.0 - spanH) * 0.5;

    double x1 = MAX(0.0, MIN(1.0, ((double)CGRectGetMinX(box) - padX) / spanW));
    double y1 = MAX(0.0, MIN(1.0, ((double)CGRectGetMinY(box) - padY) / spanH));
    double x2 = MAX(0.0, MIN(1.0, ((double)CGRectGetMaxX(box) - padX) / spanW));
    double y2 = MAX(0.0, MIN(1.0, ((double)CGRectGetMaxY(box) - padY) / spanH));
    if(x2 <= x1 || y2 <= y1) return CGRectZero;
    return CGRectMake((CGFloat)x1, (CGFloat)y1, (CGFloat)(x2 - x1), (CGFloat)(y2 - y1));
}

@implementation PGVisualIconDetection
+ (instancetype)detectionWithLabel:(NSString *)label confidence:(float)confidence normalizedRect:(CGRect)normalizedRect
{
    PGVisualIconDetection *det = [[PGVisualIconDetection alloc] init];
    det.label = label ?: @"";
    det.confidence = confidence;
    det.normalizedRect = normalizedRect;
    return det;
}
@end

@implementation PGVisualIconResult
@end

@implementation PGVisualIconDetector
{
    id _visionModel; // VNCoreMLModel (unified V2/V5 single-stage detector)
    id _refinerModel; // Optional MLModel (native 64x64 icon refiner)
    BOOL _modelLoadAttempted;
    BOOL _skipStage2Classifier; // Auto-enabled when loaded detector is unified V2+ (> 8 classes)
    CGSize _modelInputSize;     // CoreML image input dimensions (e.g. 384x640 or 512x512)
    BOOL _modelUsesLetterbox;   // YES when model metadata declares preprocess="letterbox"
    NSUInteger _stepsSinceUse;
    NSUInteger _cooldownRemaining;
    NSTimeInterval _memoryPressureUntil;
    NSMutableDictionary<NSNumber *, NSArray<PGVisualIconDetection *> *> *_cache;
    NSMutableOrderedSet<NSNumber *> *_cacheOrder;
}

- (instancetype)init
{
    self = [super init];
    if(self != nil)
    {
        _enabled = YES;
        _minimumConfidence = 0.55f;
        _adCloseMinimumConfidence = 0.75f;
        _maxDetections = PGVisualIconDefaultMaxDetections;
        _cooldownSteps = PGVisualIconDefaultCooldownSteps;
        _idleUnloadSteps = PGVisualIconDefaultIdleUnloadSteps;
        _modelURL = [PGVisualIconDetector defaultBundledModelURL];
        _clock = ^NSTimeInterval { return NSProcessInfo.processInfo.systemUptime; };
        _cache = [NSMutableDictionary dictionary];
        _cacheOrder = [NSMutableOrderedSet orderedSet];
#if TARGET_OS_IPHONE
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(handleMemoryPressure)
                                                     name:UIApplicationDidReceiveMemoryWarningNotification
                                                   object:nil];
#endif
    }
    return self;
}

- (void)dealloc
{
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

+ (PGVisualIconDetector *)sharedAdCloseDetector
{
    @synchronized([PGVisualIconDetector class])
    {
        return PGSharedAdCloseDetector;
    }
}

+ (void)setSharedAdCloseDetector:(PGVisualIconDetector *)detector
{
    @synchronized([PGVisualIconDetector class])
    {
        PGSharedAdCloseDetector = detector;
    }
}

+ (BOOL)enabledFromEnvironment:(NSDictionary<NSString *, NSString *> *)environment
{
    NSString *raw = environment[@"PEREGRINE_VISUAL_DETECTOR"] ?: environment[@"TEST_RUNNER_PEREGRINE_VISUAL_DETECTOR"];
    if(raw.length == 0) return YES;
    NSString *lower = [[raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] lowercaseString];
    if([@[@"0", @"false", @"no", @"off", @"disable", @"disabled"] containsObject:lower]) return NO;
    return YES;
}

+ (NSURL *)modelURLFromEnvironment:(NSDictionary<NSString *, NSString *> *)environment
{
    NSString *raw = environment[@"PEREGRINE_VISUAL_MODEL_PATH"] ?: environment[@"TEST_RUNNER_PEREGRINE_VISUAL_MODEL_PATH"];
    NSString *trimmed = [raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if(trimmed.length > 0 && [NSFileManager.defaultManager fileExistsAtPath:trimmed])
    {
        return [NSURL fileURLWithPath:trimmed];
    }
    return [self defaultBundledModelURL];
}

+ (NSURL *)bundledModelURLNamed:(NSString *)resourceName
{
    NSArray<NSBundle *> *bundles = @[
        [NSBundle bundleForClass:[PGVisualIconDetector class]],
        NSBundle.mainBundle
    ];
    for(NSBundle *bundle in bundles)
    {
        NSURL *compiled = [bundle URLForResource:resourceName withExtension:@"mlmodelc"];
        if(compiled != nil) return compiled;
        // CocoaPods resource bundle (see peregrine.podspec: PGVisualModel).
        NSURL *nested = [bundle URLForResource:@"PGVisualModel" withExtension:@"bundle"];
        NSBundle *nestedBundle = nested != nil ? [NSBundle bundleWithURL:nested] : nil;
        compiled = [nestedBundle URLForResource:resourceName withExtension:@"mlmodelc"];
        if(compiled != nil) return compiled;
    }
    return nil;
}

+ (NSURL *)defaultBundledModelURL
{
    return [self bundledModelURLNamed:@"PGVisualIconDetector"];
}

+ (BOOL)shouldTriggerForSource:(NSString *)source
                         nodes:(NSArray<PGElementNode *> *)nodes
                 ocrAddedNodes:(NSUInteger)ocrAddedNodes
                    screenSize:(CGSize)screenSize
                 triggerReason:(NSString **)reason
{
    if(reason != NULL) *reason = @"";
    if(screenSize.width < 2 || screenSize.height < 2) return NO;
    if([source isEqualToString:@"snapshot-outside"]) return NO;
    if([source isEqualToString:@"screenshot"])
    {
        if(reason != NULL) *reason = @"screenshot_fallback";
        return YES;
    }
    // If OCR already recovered >= 3 actionable text controls, skip CNN inference.
    if(ocrAddedNodes >= 3) return NO;
    NSString *ocrReason = nil;
    if(![PGScreenOCR shouldTriggerForSource:source nodes:nodes screenSize:screenSize triggerReason:&ocrReason])
    {
        return NO;
    }
    // On Stub screens, only trigger on opaque heterogeneous canvases (WebView/Flutter/Metal/Unity).
    if([source isEqualToString:@"stub"] && ![ocrReason isEqualToString:@"stub_heterogeneous_canvas"])
    {
        return NO;
    }
    if(reason != NULL) *reason = ocrReason.length > 0 ? ocrReason : @"low_semantic_controls";
    return YES;
}

+ (NSDictionary<NSString *, NSNumber *> *)defaultUnifiedClassMinimumConfidences
{
    static NSDictionary<NSString *, NSNumber *> *thresholds = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        // Focal-Loss calibrated thresholds for unified V2+ RetinaNet models:
        // rare safety/escape classes use lower recall-preserving thresholds while
        // dense generic classes stay stricter to avoid candidate noise.
        thresholds = @{
            @"close_icon": @(0.34f),
            @"skip_icon": @(0.24f),
            @"ad_badge": @(0.28f),
            @"back_icon": @(0.30f),
            @"play_pause": @(0.32f),
            @"more_menu": @(0.35f),
            @"purchase_cta": @(0.30f),
            @"destructive_icon": @(0.30f),
            @"toggle_switch": @(0.32f),
            @"text_input": @(0.35f),
            @"button_text": @(0.35f),
            @"icon_button": @(0.35f),
            @"list_card": @(0.35f),
            @"tab_item": @(0.35f),
            @"popup_modal": @(0.35f)
        };
    });
    return thresholds;
}

+ (nullable NSDictionary<NSString *, NSNumber *> *)parseClassThresholdsJSON:(NSString *)rawJSON
{
    if(![rawJSON isKindOfClass:[NSString class]] || rawJSON.length == 0) return nil;
    NSData *data = [rawJSON dataUsingEncoding:NSUTF8StringEncoding];
    if(data.length == 0) return nil;
    id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if(![parsed isKindOfClass:[NSDictionary class]]) return nil;
    NSMutableDictionary<NSString *, NSNumber *> *merged = [[self defaultUnifiedClassMinimumConfidences] mutableCopy];
    BOOL anyValid = NO;
    for(id key in (NSDictionary *)parsed)
    {
        if(![key isKindOfClass:[NSString class]]) continue;
        id val = ((NSDictionary *)parsed)[key];
        if(![val respondsToSelector:@selector(floatValue)]) continue;
        float f = [val floatValue];
        if(!isfinite(f) || f <= 0.0f || f > 1.0f) continue;
        NSString *norm = [[(NSString *)key lowercaseString] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if(norm.length == 0) continue;
        merged[norm] = @(f);
        anyValid = YES;
    }
    return anyValid ? [merged copy] : nil;
}

+ (PGVisualIconResult *)mergeDetections:(NSArray<PGVisualIconDetection *> *)detections
                              intoNodes:(NSArray<PGElementNode *> *)nodes
                             screenSize:(CGSize)screenSize
                      minimumConfidence:(float)minimumConfidence
{
    return [self mergeDetections:detections
                       intoNodes:nodes
                      screenSize:screenSize
               minimumConfidence:minimumConfidence
         classMinimumConfidences:nil];
}

+ (PGVisualIconResult *)mergeDetections:(NSArray<PGVisualIconDetection *> *)detections
                              intoNodes:(NSArray<PGElementNode *> *)nodes
                             screenSize:(CGSize)screenSize
                      minimumConfidence:(float)minimumConfidence
                classMinimumConfidences:(NSDictionary<NSString *, NSNumber *> *)classMinimumConfidences
{
    PGVisualIconResult *res = [[PGVisualIconResult alloc] init];
    res.nodes = nodes ?: @[];
    res.detectedCount = detections.count;
    res.addedNodes = 0;
    res.classCounts = @{};
    res.visualEvidence = @[];
    if(detections.count == 0 || screenSize.width < 2 || screenSize.height < 2) return res;

    NSArray<PGElementNode *> *existingFlat = [PGElementNode flattenedNodes:res.nodes];
    NSMutableArray<PGElementNode *> *merged = [res.nodes mutableCopy];
    NSMutableArray<PGElementNode *> *added = [NSMutableArray array];
    NSMutableArray<NSArray<NSNumber *> *> *blockedRects = [NSMutableArray array];
    NSMutableDictionary<NSString *, NSNumber *> *counts = [NSMutableDictionary dictionary];
    NSMutableArray<NSDictionary<NSString *, id> *> *evidence = [NSMutableArray array];
    NSSet<NSString *> *blocked = PGVisualBlockedSafetyClasses();
    NSSet<NSString *> *actionable = PGVisualActionableIconClasses();

    NSUInteger index = 0;
    for(PGVisualIconDetection *det in detections)
    {
        NSString *cls = [det.label.lowercaseString stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        NSNumber *clsThreshold = classMinimumConfidences[cls];
        float effectiveThreshold = clsThreshold != nil ? clsThreshold.floatValue : minimumConfidence;
        if(cls.length == 0 || det.confidence < effectiveThreshold || !isfinite(det.confidence)) continue;
        counts[cls] = @(counts[cls].unsignedIntegerValue + 1);
        CGRect evNorm = det.normalizedRect;
        if(isfinite(evNorm.origin.x) && isfinite(evNorm.origin.y) && isfinite(evNorm.size.width) && isfinite(evNorm.size.height) &&
           evNorm.size.width > 0 && evNorm.size.height > 0 && evNorm.origin.x >= 0 && evNorm.origin.y >= 0 &&
           CGRectGetMaxX(evNorm) <= 1.001 && CGRectGetMaxY(evNorm) <= 1.001)
        {
            double topY = MAX(0.0, MIN(1.0, 1.0 - CGRectGetMaxY(evNorm)));
            [evidence addObject:@{
                @"class": cls,
                @"x": @(evNorm.origin.x),
                @"y": @(topY),
                @"w": @(evNorm.size.width),
                @"h": @(evNorm.size.height)
            }];
        }
        // Hard safety guardrail: never turn ad_badge, purchase_cta, destructive_icon, or non-actionable classes into clickable targets.
        if([blocked containsObject:cls])
        {
            CGRect bnorm = det.normalizedRect;
            if(isfinite(bnorm.origin.x) && isfinite(bnorm.origin.y) && bnorm.size.width > 0 && bnorm.size.height > 0)
            {
                PGElementRect bpt = [PGScreenOCR pointRectForNormalizedRect:bnorm screenSize:screenSize];
                if(bpt.width > 0 && bpt.height > 0)
                    [blockedRects addObject:@[@(bpt.left), @(bpt.top), @(bpt.width), @(bpt.height)]];
            }
            continue;
        }
        if(![actionable containsObject:cls]) continue;
        CGRect norm = det.normalizedRect;
        if(!isfinite(norm.origin.x) || !isfinite(norm.origin.y) || !isfinite(norm.size.width) || !isfinite(norm.size.height) ||
           norm.size.width <= 0 || norm.size.height <= 0 || norm.origin.x < 0 || norm.origin.y < 0 ||
           CGRectGetMaxX(norm) > 1.001 || CGRectGetMaxY(norm) > 1.001) continue;
        // Skip status-bar band (top 4% portrait / 3% landscape) and bottom 3% Home Indicator band.
        BOOL isLandscape = screenSize.width > screenSize.height;
        if(norm.origin.y >= (isLandscape ? 0.97 : 0.96)) continue;
        if(CGRectGetMaxY(norm) <= 0.03) continue;

        PGElementRect pt = [PGScreenOCR pointRectForNormalizedRect:norm screenSize:screenSize];
        if(pt.width < 12 || pt.height < 12) continue;
        BOOL isCard = [cls isEqualToString:@"list_card"];
        CGFloat maxW = isCard ? 0.95 : 0.45;
        CGFloat maxH = isCard ? 0.48 : 0.35;
        if(pt.width > (NSInteger)(screenSize.width * maxW) && pt.height > (NSInteger)(screenSize.height * maxH)) continue;

        BOOL overlapsExisting = NO;
        for(PGElementNode *existing in existingFlat)
        {
            if(!existing.visible || !(existing.clickable || existing.interactive)) continue;
            if([PGScreenOCR iouBetween:pt and:existing.rect] >= PGVisualIconIoUDedupThreshold)
            {
                overlapsExisting = YES;
                break;
            }
        }
        if(overlapsExisting) continue;
        BOOL overlapsAdded = NO;
        for(PGElementNode *prev in added)
        {
            if([PGScreenOCR iouBetween:pt and:prev.rect] >= PGVisualIconIoUDedupThreshold)
            {
                overlapsAdded = YES;
                break;
            }
        }
        if(overlapsAdded) continue;

        PGElementNode *node = [[PGElementNode alloc] init];
        node.type = PGVisualNodeTypeForClass(cls);
        node.rawType = @"VisualIcon";
        node.identifier = [NSString stringWithFormat:@"visual-icon:%@", cls];
        node.label = PGVisualDisplayLabelForClass(cls);
        node.value = @"";
        node.controller = @"";
        node.path = [NSString stringWithFormat:@"visual-icon/%@/%lu", cls, (unsigned long)index++];
        node.rect = pt;
        node.visible = YES;
        node.clickable = YES;
        node.interactive = YES;
        node.enabled = @YES;
        node.children = @[];
        node.visibility = [PGVisibilityEvidence evidenceFromFields:@{
            @"version": @1,
            @"basis": @"pixels",
            @"state": @"unknown"
        }];
        [added addObject:node];
        [merged addObject:node];
    }
    // Suppress unlabeled pixel holes, synthetic visual-icon:* and ocr-button targets overlapping blocked safety classes.
    if(blockedRects.count > 0 && merged.count > 0)
    {
        NSMutableArray<PGElementNode *> *filtered = [NSMutableArray arrayWithCapacity:merged.count];
        for(PGElementNode *node in merged)
        {
            BOOL isUnlabeledHole = node.label.length == 0 && node.value.length == 0 && ([node.path hasPrefix:@"area-"] || [node.type hasPrefix:@"area-"]);
            BOOL isSynthetic = [node.rawType isEqualToString:@"VisualIcon"] || [node.identifier hasPrefix:@"visual-icon:"] || [node.type.lowercaseString hasPrefix:@"ocr-"];
            BOOL suppressed = NO;
            if((isUnlabeledHole || isSynthetic) && node.rect.width > 0 && node.rect.height > 0)
            {
                CGPoint center = CGPointMake(node.rect.left + node.rect.width * 0.5, node.rect.top + node.rect.height * 0.5);
                for(NSArray<NSNumber *> *bv in blockedRects)
                {
                    PGElementRect bpt = (PGElementRect){bv[0].integerValue, bv[1].integerValue, bv[2].integerValue, bv[3].integerValue};
                    CGRect br = CGRectMake(bpt.left, bpt.top, bpt.width, bpt.height);
                    if(CGRectContainsPoint(br, center) || [PGScreenOCR iouBetween:node.rect and:bpt] >= 0.30) { suppressed = YES; break; }
                }
            }
            if(suppressed) [added removeObjectIdenticalTo:node];
            else [filtered addObject:node];
        }
        merged = filtered;
    }
    res.nodes = [merged copy];
    res.addedNodes = added.count;
    res.classCounts = [counts copy];
    res.visualEvidence = [evidence copy];
    return res;
}

+ (PGElementNode *)adCloseNodeFromDetections:(NSArray<PGVisualIconDetection *> *)detections
                                  screenSize:(CGSize)screenSize
                           minimumConfidence:(float)minimumConfidence
{
    if(detections.count == 0 || screenSize.width < 2 || screenSize.height < 2) return nil;
    NSSet<NSString *> *closeClasses = PGVisualAdCloseClasses();
    PGVisualIconDetection *best = nil;
    for(PGVisualIconDetection *det in detections)
    {
        NSString *cls = [det.label.lowercaseString stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if(![closeClasses containsObject:cls]) continue;
        if(!isfinite(det.confidence) || det.confidence < minimumConfidence || det.confidence > 1.0f) continue;
        CGRect norm = det.normalizedRect;
        if(!isfinite(norm.origin.x) || !isfinite(norm.origin.y) || !isfinite(norm.size.width) || !isfinite(norm.size.height) ||
           norm.size.width <= 0 || norm.size.height <= 0) continue;
        // Vision origin is bottom-left: top corner band adapts to portrait vs landscape orientation.
        BOOL isLandscape = screenSize.width > screenSize.height;
        if(CGRectGetMinY(norm) < (isLandscape ? 0.72 : 0.78)) continue;
        if(!(CGRectGetMaxX(norm) <= (isLandscape ? 0.20 : 0.25) || CGRectGetMinX(norm) >= (isLandscape ? 0.80 : 0.75))) continue;
        PGElementRect pt = [PGScreenOCR pointRectForNormalizedRect:norm screenSize:screenSize];
        if(pt.width < 10 || pt.width > 56 || pt.height < 10 || pt.height > 56) continue;
        if(best == nil || det.confidence > best.confidence) best = det;
    }
    if(best == nil) return nil;
    PGElementRect pt = [PGScreenOCR pointRectForNormalizedRect:best.normalizedRect screenSize:screenSize];
    PGElementNode *node = [[PGElementNode alloc] init];
    node.type = @"Button";
    node.identifier = @"";
    node.label = @"Visual ad close";
    node.value = @"";
    node.controller = @"";
    node.path = @"";
    node.rect = pt;
    node.visible = YES;
    node.interactive = YES;
    node.clickable = YES;
    node.children = @[];
    node.visibility = [PGVisibilityEvidence evidenceFromFields:@{@"version": @1, @"basis": @"pixels", @"state": @"unknown"}];
    return node;
}

- (BOOL)isModelAvailable
{
    if(self.detector != nil) return YES;
    if(_visionModel != nil) return YES;
    return self.modelURL != nil && [NSFileManager.defaultManager fileExistsAtPath:self.modelURL.path];
}

- (BOOL)ensureModelLoaded
{
    if(self.detector != nil) return YES;
    if(_visionModel != nil) return YES;
    if(_modelLoadAttempted) return NO;
    _modelLoadAttempted = YES;
    if(self.modelURL == nil || ![NSFileManager.defaultManager fileExistsAtPath:self.modelURL.path]) return NO;
    if(@available(iOS 12.0, macOS 10.14, *))
    {
        @try {
            MLModelConfiguration *cfg = [[MLModelConfiguration alloc] init];
            cfg.computeUnits = MLComputeUnitsAll;
            NSError *error = nil;
            MLModel *mlModel = [MLModel modelWithContentsOfURL:self.modelURL configuration:cfg error:&error];
            if(mlModel == nil || error != nil)
            {
                NSLog(@"visual model load failed %@: %@", self.modelURL.lastPathComponent, error.localizedDescription ?: @"unknown");
                return NO;
            }
            VNCoreMLModel *vnModel = [VNCoreMLModel modelForMLModel:mlModel error:&error];
            if(vnModel == nil || error != nil)
            {
                NSLog(@"visual model wrap failed %@: %@", self.modelURL.lastPathComponent, error.localizedDescription ?: @"unknown");
                return NO;
            }
            _visionModel = vnModel;
            _modelInputSize = CGSizeMake(384.0, 640.0);
            _modelUsesLetterbox = NO;
            MLFeatureDescription *imgInput = mlModel.modelDescription.inputDescriptionsByName[@"image"];
            if(imgInput == nil || imgInput.imageConstraint == nil)
            {
                for(MLFeatureDescription *desc in mlModel.modelDescription.inputDescriptionsByName.allValues)
                {
                    if(desc.type == MLFeatureTypeImage && desc.imageConstraint != nil)
                    {
                        imgInput = desc;
                        break;
                    }
                }
            }
            if(imgInput.imageConstraint != nil && imgInput.imageConstraint.pixelsWide > 0 && imgInput.imageConstraint.pixelsHigh > 0)
            {
                _modelInputSize = CGSizeMake((CGFloat)imgInput.imageConstraint.pixelsWide,
                                             (CGFloat)imgInput.imageConstraint.pixelsHigh);
            }
            NSDictionary *creatorMeta = mlModel.modelDescription.metadata[MLModelCreatorDefinedKey];
            if([creatorMeta isKindOfClass:[NSDictionary class]])
            {
                NSString *prep = [creatorMeta[@"preprocess"] isKindOfClass:[NSString class]] ? creatorMeta[@"preprocess"] : nil;
                _modelUsesLetterbox = [[prep lowercaseString] isEqualToString:@"letterbox"];
            }
            NSUInteger classCount = 0;
            if(@available(iOS 14.0, macOS 11.0, *))
            {
                classCount = mlModel.modelDescription.classLabels.count;
            }
            if(classCount == 0 && [creatorMeta isKindOfClass:[NSDictionary class]])
            {
                NSString *classesCSV = [creatorMeta[@"classes"] isKindOfClass:[NSString class]] ? creatorMeta[@"classes"] : nil;
                if(classesCSV.length > 0)
                {
                    classCount = [classesCSV componentsSeparatedByString:@","].count;
                }
                else
                {
                    NSString *tax = [creatorMeta[@"taxonomy"] isKindOfClass:[NSString class]] ? creatorMeta[@"taxonomy"] : nil;
                    if([[tax lowercaseString] isEqualToString:@"v2"]) classCount = 15;
                }
            }
            _skipStage2Classifier = (classCount > 8);
            if(_skipStage2Classifier)
            {
                if(self.classMinimumConfidences == nil)
                {
                    NSString *rawThresholds = [creatorMeta isKindOfClass:[NSDictionary class]] ? creatorMeta[@"peregrine_class_thresholds"] : nil;
                    NSDictionary<NSString *, NSNumber *> *fromMeta = [PGVisualIconDetector parseClassThresholdsJSON:rawThresholds];
                    self.classMinimumConfidences = fromMeta ?: [PGVisualIconDetector defaultUnifiedClassMinimumConfidences];
                }
                if(self.adCloseMinimumConfidence >= 0.70f)
                {
                    self.adCloseMinimumConfidence = 0.40f;
                }
                NSLog(@"visual model loaded %@ (unified %lu classes; per-class thresholds active)",
                      self.modelURL.lastPathComponent, (unsigned long)classCount);
            }
            else
            {
                NSLog(@"visual model loaded %@", self.modelURL.lastPathComponent);
            }
            NSURL *refURL = [PGVisualIconDetector bundledModelURLNamed:@"PGVisualIconRefiner"];
            if(refURL != nil && [NSFileManager.defaultManager fileExistsAtPath:refURL.path]) {
                MLModelConfiguration *refCfg = [[MLModelConfiguration alloc] init];
                refCfg.computeUnits = MLComputeUnitsAll;
                NSError *refErr = nil;
                MLModel *refML = [MLModel modelWithContentsOfURL:refURL configuration:refCfg error:&refErr];
                if(refML != nil && refErr == nil) {
                    _refinerModel = refML;
                    NSLog(@"visual icon refiner loaded %@", refURL.lastPathComponent);
                }
            }
            return YES;
        } @catch (NSException *exception) {
            NSLog(@"visual model load exception %@", exception.reason ?: exception.name);
            return NO;
        }
    }
    return NO;
}

- (void)noteActionExecuted { @synchronized(self) { _cooldownRemaining = 0; } }

- (void)noteStepUnused
{
    @synchronized(self) {
        if(_cooldownRemaining > 0) _cooldownRemaining--;
        if(_visionModel != nil && ++_stepsSinceUse >= self.idleUnloadSteps) [self unloadModel];
    }
}

- (void)unloadModel
{
    @synchronized(self) {
        _visionModel = nil; _refinerModel = nil; _modelLoadAttempted = NO; _skipStage2Classifier = NO; _stepsSinceUse = 0;
    }
}

- (void)resetCache
{
    @synchronized(self) { [_cache removeAllObjects]; [_cacheOrder removeAllObjects]; _cooldownRemaining = 0; }
}

- (void)handleMemoryPressure
{
    BOOL wasLoaded = NO;
    @synchronized(self) {
        wasLoaded = (_visionModel != nil);
        [self unloadModel]; [self resetCache];
        _cooldownRemaining = MAX(_cooldownRemaining, (NSUInteger)12);
        _memoryPressureUntil = NSProcessInfo.processInfo.systemUptime + 15.0;
    }
    if(wasLoaded) NSLog(@"visual model unloaded due to memory pressure (cooldown 12 steps)");
}

- (PGVisualIconDetection *)refineDetection:(PGVisualIconDetection *)det onNativeImage:(CGImageRef)image refiner:(id)refModel didInfer:(BOOL *)didInfer
{
    if(didInfer != NULL) *didInfer = NO;
    if(refModel == nil || image == NULL || det == nil || det.confidence < 0.15f) return det;
    NSString *cls = [det.label.lowercaseString stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    CGRect box = det.normalizedRect;
    BOOL isCand = ([@[@"icon_button", @"close_icon", @"back_icon", @"more_menu", @"play_pause"] containsObject:cls] ||
                   ([cls isEqualToString:@"button_text"] && box.size.width <= 0.16 && box.size.height <= 0.08));
    if(!isCand) return det;
    if(@available(iOS 12.0, macOS 10.14, *))
    {
        CGImageRef cropped = NULL; CVPixelBufferRef pb = NULL; CGContextRef ctx = NULL; CGColorSpaceRef cs = NULL;
        @try {
            double iw = (double)CGImageGetWidth(image), ih = (double)CGImageGetHeight(image);
            if(iw < 4.0 || ih < 4.0) return det;
            double topY = 1.0 - CGRectGetMaxY(box);
            double cx = CGRectGetMidX(box) * iw, cy = (topY + CGRectGetHeight(box) * 0.5) * ih;
            double side = MAX(MAX(8.0, CGRectGetWidth(box) * iw), MAX(8.0, CGRectGetHeight(box) * ih)) * 1.45;
            double x1 = MAX(0.0, round(cx - side * 0.5)), y1 = MAX(0.0, round(cy - side * 0.5));
            double x2 = MIN(iw, round(cx + side * 0.5)), y2 = MIN(ih, round(cy + side * 0.5));
            cropped = CGImageCreateWithImageInRect(image, CGRectMake(x1, y1, MAX(2.0, x2 - x1), MAX(2.0, y2 - y1)));
            if(cropped == NULL) return det;
            NSDictionary *attrs = @{(id)kCVPixelBufferCGImageCompatibilityKey: @YES, (id)kCVPixelBufferCGBitmapContextCompatibilityKey: @YES};
            if(CVPixelBufferCreate(kCFAllocatorDefault, 64, 64, kCVPixelFormatType_32BGRA, (__bridge CFDictionaryRef)attrs, &pb) != kCVReturnSuccess || pb == NULL) return det;
            CVPixelBufferLockBaseAddress(pb, 0);
            cs = CGColorSpaceCreateDeviceRGB();
            ctx = CGBitmapContextCreate(CVPixelBufferGetBaseAddress(pb), 64, 64, 8, CVPixelBufferGetBytesPerRow(pb), cs,
                                        kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
            BOOL drew = (ctx != NULL);
            if(drew) { CGContextSetInterpolationQuality(ctx, kCGInterpolationMedium); CGContextDrawImage(ctx, CGRectMake(0, 0, 64, 64), cropped); CGContextRelease(ctx); ctx = NULL; }
            CVPixelBufferUnlockBaseAddress(pb, 0);
            if(!drew) return det;
            if(didInfer != NULL) *didInfer = YES;
            MLDictionaryFeatureProvider *inFeat = [[MLDictionaryFeatureProvider alloc] initWithDictionary:@{@"image": [MLFeatureValue featureValueWithPixelBuffer:pb]} error:nil];
            id<MLFeatureProvider> outFeat = [(MLModel *)refModel predictionFromFeatures:inFeat error:nil];
            MLMultiArray *arr = [outFeat featureValueForName:@"probs"].multiArrayValue;
            if(arr == nil || arr.count < 5) return det;
            NSInteger bestIdx = 0; float bestP = -1.0f;
            for(NSInteger k = 0; k < MIN((NSInteger)arr.count, 6); k++) { float v = arr[k].floatValue; if(v > bestP) { bestP = v; bestIdx = k; } }
            static NSArray<NSString *> *kRefClasses = nil;
            static dispatch_once_t once; dispatch_once(&once, ^{ kRefClasses = @[@"other_icon", @"close_icon", @"back_icon", @"more_menu", @"play_pause", @"skip_icon"]; });
            if(bestIdx == 1 && bestP >= 0.92f) return [PGVisualIconDetection detectionWithLabel:@"close_icon" confidence:bestP normalizedRect:box];
            if((bestIdx == 2 || bestIdx == 3 || bestIdx == 4) && bestP >= 0.80f) return [PGVisualIconDetection detectionWithLabel:kRefClasses[bestIdx] confidence:bestP normalizedRect:box];
            if([cls isEqualToString:@"close_icon"] && bestIdx == 0 && bestP >= 0.50f) return [PGVisualIconDetection detectionWithLabel:@"icon_button" confidence:det.confidence normalizedRect:box];
        } @catch (NSException *ignored) {
        } @finally {
            if(ctx != NULL) CGContextRelease(ctx);
            if(cs != NULL) CGColorSpaceRelease(cs);
            if(pb != NULL) CVPixelBufferRelease(pb);
            if(cropped != NULL) CGImageRelease(cropped);
        }
    }
    return det;
}

- (nullable NSArray<PGVisualIconDetection *> *)runDetectionOnImage:(CGImageRef)image
{
    if(self.detector != nil) return self.detector(image) ?: @[];
    VNCoreMLModel *vnModel = nil; id refModel = nil; CGSize dstSize = CGSizeMake(384.0, 640.0); BOOL modelLB = NO;
    @synchronized(self) {
        if(image == NULL || ![self ensureModelLoaded]) return nil;
        vnModel = (VNCoreMLModel *)_visionModel; refModel = _refinerModel;
        if(_modelInputSize.width > 0.0 && _modelInputSize.height > 0.0) dstSize = _modelInputSize;
        modelLB = _modelUsesLetterbox;
    }
    if(vnModel == nil) return nil;
    if(@available(iOS 12.0, macOS 10.14, *))
    {
        CGImageRef letterboxedImage = NULL;
        @try {
            VNCoreMLRequest *request = [[VNCoreMLRequest alloc] initWithModel:vnModel];
            request.imageCropAndScaleOption = VNImageCropAndScaleOptionScaleFill;
            CGSize srcSize = CGSizeMake((CGFloat)CGImageGetWidth(image), (CGFloat)CGImageGetHeight(image));
            BOOL useLetterbox = PGVisualShouldUseLetterbox(srcSize, dstSize, modelLB);
            CGImageRef inferImage = image;
            if(useLetterbox) {
                letterboxedImage = PGVisualCreateLetterboxedCGImage(image, dstSize);
                if(letterboxedImage != NULL) inferImage = letterboxedImage; else useLetterbox = NO;
            }
            VNImageRequestHandler *handler = [[VNImageRequestHandler alloc] initWithCGImage:inferImage options:@{}];
            NSError *error = nil;
            if(![handler performRequests:@[request] error:&error] || error != nil) return nil;
            static const NSUInteger kMaxPriorityDetections = 16;
            static const NSUInteger kMaxRefinerCallsPerFrame = 8;
            NSSet<NSString *> *priorityClasses = PGVisualPriorityClasses();
            NSMutableArray<PGVisualIconDetection *> *priorityFound = [NSMutableArray array];
            NSMutableArray<PGVisualIconDetection *> *generalFound = [NSMutableArray array];
            NSUInteger refinerCalls = 0;
            for(id obs in request.results)
            {
                if(priorityFound.count >= kMaxPriorityDetections && generalFound.count >= self.maxDetections) break;
                if(![obs isKindOfClass:[VNRecognizedObjectObservation class]]) continue;
                VNRecognizedObjectObservation *obj = (VNRecognizedObjectObservation *)obs;
                VNClassificationObservation *top = obj.labels.firstObject;
                if(top == nil) continue;
                NSString *cls = [top.identifier.lowercaseString stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
                BOOL isPriority = [priorityClasses containsObject:cls];
                if(isPriority ? (priorityFound.count >= kMaxPriorityDetections) : (generalFound.count >= self.maxDetections)) continue;
                CGRect normBox = useLetterbox ? PGVisualUnletterboxNormalizedRect(obj.boundingBox, srcSize, dstSize) : obj.boundingBox;
                if(CGRectIsEmpty(normBox)) continue;
                PGVisualIconDetection *det = [PGVisualIconDetection detectionWithLabel:top.identifier confidence:top.confidence normalizedRect:normBox];
                if(refModel != nil && refinerCalls < kMaxRefinerCallsPerFrame && top.confidence >= 0.15f)
                {
                    BOOL didInfer = NO;
                    det = [self refineDetection:det onNativeImage:image refiner:refModel didInfer:&didInfer];
                    if(didInfer) refinerCalls++;
                    cls = [det.label.lowercaseString stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
                    isPriority = [priorityClasses containsObject:cls];
                }
                if(isPriority) { if(priorityFound.count < kMaxPriorityDetections) [priorityFound addObject:det]; }
                else { if(generalFound.count < self.maxDetections) [generalFound addObject:det]; }
            }
            if(priorityFound.count == 0) return generalFound;
            if(generalFound.count == 0) return priorityFound;
            return [priorityFound arrayByAddingObjectsFromArray:generalFound];
        } @catch (NSException *exception) {
            return nil;
        } @finally {
            if(letterboxedImage != NULL) CGImageRelease(letterboxedImage);
        }
    }
    return nil;
}

- (PGVisualIconResult *)augmentNodes:(NSArray<PGElementNode *> *)nodes
                              source:(NSString *)source
                               image:(CGImageRef)image
                          screenSize:(CGSize)screenSize
                         fingerprint:(uint64_t)fingerprint
                       ocrAddedNodes:(NSUInteger)ocrAddedNodes
{
    PGVisualIconResult *noop = [[PGVisualIconResult alloc] init];
    noop.nodes = nodes ?: @[];
    noop.triggered = NO;
    noop.modelAvailable = [self isModelAvailable];
    noop.triggerReason = @"";
    noop.classCounts = @{};
    noop.visualEvidence = @[];

    if(!self.enabled || !noop.modelAvailable)
    {
        @synchronized(self) { if(_visionModel != nil && ++_stepsSinceUse >= self.idleUnloadSteps) [self unloadModel]; }
        return noop;
    }

    NSString *reason = nil;
    if(![PGVisualIconDetector shouldTriggerForSource:source nodes:nodes ocrAddedNodes:ocrAddedNodes screenSize:screenSize triggerReason:&reason])
    {
        [self noteStepUnused];
        return noop;
    }

    if(fingerprint != 0)
    {
        NSArray<PGVisualIconDetection *> *cached = nil;
        @synchronized(self) {
            cached = _cache[@(fingerprint)];
            if(cached != nil) { [_cacheOrder removeObject:@(fingerprint)]; [_cacheOrder addObject:@(fingerprint)]; _stepsSinceUse = 0; }
        }
        if(cached != nil)
        {
            PGVisualIconResult *res = [PGVisualIconDetector mergeDetections:cached intoNodes:nodes screenSize:screenSize minimumConfidence:self.minimumConfidence classMinimumConfidences:self.classMinimumConfidences];
            res.triggered = YES; res.cacheHit = YES; res.modelAvailable = YES; res.triggerReason = reason ?: @"";
            return res;
        }
    }

    @synchronized(self) {
        if(_memoryPressureUntil > NSProcessInfo.processInfo.systemUptime) return noop;
        if(_cooldownRemaining > 0) { _cooldownRemaining--; return noop; }
    }
    if(image == NULL && self.detector == nil) return noop;
    // A model that cannot load must not be reported as available nor poison the cache with empty results.
    BOOL loaded = YES;
    if(self.detector == nil) { @synchronized(self) { loaded = [self ensureModelLoaded]; } }
    if(!loaded) { noop.modelAvailable = NO; return noop; }
    NSTimeInterval started = self.clock();
    NSArray<PGVisualIconDetection *> *detections = [self runDetectionOnImage:image];
    double elapsed = (self.clock() - started) * 1000.0;
    @synchronized(self) { _stepsSinceUse = 0; _cooldownRemaining = self.cooldownSteps; }
    if(detections != nil) [self cacheDetections:detections forFingerprint:fingerprint];

    PGVisualIconResult *res = [PGVisualIconDetector mergeDetections:(detections ?: @[]) intoNodes:nodes screenSize:screenSize minimumConfidence:self.minimumConfidence classMinimumConfidences:self.classMinimumConfidences];
    res.triggered = YES;
    res.cacheHit = NO;
    res.modelAvailable = YES;
    res.durationMillis = elapsed > 0.0 ? elapsed : 0.0;
    res.triggerReason = reason ?: @"";
    return res;
}

- (void)cacheDetections:(NSArray<PGVisualIconDetection *> *)detections forFingerprint:(uint64_t)fingerprint
{
    if(fingerprint == 0) return;
    @synchronized(self) {
        NSNumber *key = @(fingerprint);
        _cache[key] = detections ?: @[];
        [_cacheOrder removeObject:key];
        [_cacheOrder addObject:key];
        while(_cacheOrder.count > PGVisualIconCacheCapacity)
        {
            NSNumber *evict = _cacheOrder.firstObject;
            [_cacheOrder removeObjectAtIndex:0];
            if(evict != nil) [_cache removeObjectForKey:evict];
        }
    }
}

- (PGElementNode *)adCloseNodeInImage:(CGImageRef)image screenSize:(CGSize)screenSize
{
    // Never cache ad-close probes via sparse pixel hashing: a late-appearing X after an ad
    // countdown only changes a few dozen pixels and would otherwise hit a stale empty entry.
    return [self adCloseNodeInImage:image screenSize:screenSize fingerprint:0];
}

- (PGElementNode *)adCloseNodeInImage:(CGImageRef)image screenSize:(CGSize)screenSize fingerprint:(uint64_t)fingerprint
{
    if(!self.enabled || ![self isModelAvailable]) return nil;
    if(image == NULL && self.detector == nil) return nil;
    NSArray<PGVisualIconDetection *> *detections = nil;
    @synchronized(self) {
        if(fingerprint != 0)
        {
            detections = _cache[@(fingerprint)];
            if(detections != nil) { [_cacheOrder removeObject:@(fingerprint)]; [_cacheOrder addObject:@(fingerprint)]; }
        }
        if(detections == nil && _memoryPressureUntil > NSProcessInfo.processInfo.systemUptime) return nil;
    }
    if(detections == nil)
    {
        detections = [self runDetectionOnImage:image];
        if(detections != nil) [self cacheDetections:detections forFingerprint:fingerprint];
    }
    @synchronized(self) { _stepsSinceUse = 0; }
    return [PGVisualIconDetector adCloseNodeFromDetections:(detections ?: @[]) screenSize:screenSize minimumConfidence:self.adCloseMinimumConfidence];
}

@end
