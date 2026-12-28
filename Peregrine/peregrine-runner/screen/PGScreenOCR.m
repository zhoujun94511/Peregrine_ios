#import "PGScreenOCR.h"
#import "PGLexicon.h"
#import "PGOverlayRules.h"
#import "PGVisibilityEvidence.h"
#import "PGVisualControlEvidence.h"
#import <Vision/Vision.h>
#include <math.h>

static const float PGScreenOCRDefaultMinConfidence = 0.55f;
static const NSUInteger PGScreenOCRDefaultMaxBoxes = 40;
static const NSUInteger PGScreenOCRDefaultCooldownSteps = 2;
static const NSUInteger PGScreenOCRCacheLimit = 32;
static const double PGScreenOCRIoUMergeThreshold = 0.50;

static BOOL PGScreenOCRSizeValid(CGSize size)
{
    return isfinite(size.width) && isfinite(size.height) &&
           size.width >= 32.0 && size.height >= 32.0 &&
           size.width < (double)NSIntegerMax / 4.0 &&
           size.height < (double)NSIntegerMax / 4.0;
}

static BOOL PGScreenOCRNormalizedRectValid(CGRect rect)
{
    return isfinite(rect.origin.x) && isfinite(rect.origin.y) &&
           isfinite(rect.size.width) && isfinite(rect.size.height) &&
           rect.size.width > 0.0 && rect.size.height > 0.0 &&
           rect.origin.x >= 0.0 && rect.origin.y >= 0.0 &&
           CGRectGetMaxX(rect) <= 1.0001 && CGRectGetMaxY(rect) <= 1.0001;
}

static PGElementNode *PGScreenOCRCloneNode(PGElementNode *source)
{
    PGElementNode *copy = [[PGElementNode alloc] init];
    copy.type = source.type;
    copy.rawType = source.rawType;
    copy.rect = source.rect;
    copy.geometry = source.geometry;
    copy.hitTest = source.hitTest;
    copy.visibility = source.visibility;
    copy.ownership = source.ownership;
    copy.identifier = source.identifier;
    copy.label = source.label;
    copy.value = source.value;
    copy.controller = source.controller;
    copy.path = source.path;
    copy.enabled = source.enabled;
    copy.visible = source.visible;
    copy.interactive = source.interactive;
    copy.scrollable = source.scrollable;
    copy.clickable = source.clickable;
    copy.sheet = source.sheet;
    if(source.children.count > 0)
    {
        NSMutableArray<PGElementNode *> *children = [NSMutableArray arrayWithCapacity:source.children.count];
        for(PGElementNode *child in source.children)
        {
            [children addObject:PGScreenOCRCloneNode(child)];
        }
        copy.children = children;
    }
    else
    {
        copy.children = @[];
    }
    return copy;
}

@implementation PGScreenOCRBox
+ (instancetype)boxWithText:(NSString *)text confidence:(float)confidence normalizedRect:(CGRect)normalizedRect
{
    PGScreenOCRBox *box = [[PGScreenOCRBox alloc] init];
    box.text = text ?: @"";
    box.confidence = confidence;
    box.normalizedRect = normalizedRect;
    return box;
}
@end

@implementation PGScreenOCRResult
@end

@implementation PGScreenOCR
{
    NSMutableDictionary<NSNumber *, NSArray<PGScreenOCRBox *> *> *_cache;
    NSMutableArray<NSNumber *> *_cacheOrder;
    NSUInteger _stepsSinceRun;
    BOOL _hasRunOnce;
}

- (instancetype)init
{
    self = [super init];
    if(self != nil)
    {
        _enabled = [PGScreenOCR enabledFromEnvironment:NSProcessInfo.processInfo.environment];
        _minimumConfidence = PGScreenOCRDefaultMinConfidence;
        _maxBoxes = PGScreenOCRDefaultMaxBoxes;
        _cooldownSteps = PGScreenOCRDefaultCooldownSteps;
        _clock = ^NSTimeInterval { return NSProcessInfo.processInfo.systemUptime; };
        _cache = [NSMutableDictionary dictionary];
        _cacheOrder = [NSMutableArray array];
    }
    return self;
}

+ (BOOL)enabledFromEnvironment:(NSDictionary<NSString *, NSString *> *)environment
{
    NSString *raw = environment[@"PEREGRINE_OCR_FALLBACK"] ?: environment[@"TEST_RUNNER_PEREGRINE_OCR_FALLBACK"];
    if(raw.length == 0) return YES;
    NSString *lower = [[raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] lowercaseString];
    if([lower isEqual:@"off"] || [lower isEqual:@"0"] || [lower isEqual:@"false"] || [lower isEqual:@"no"])
    {
        return NO;
    }
    return YES;
}

+ (BOOL)shouldTriggerForSource:(NSString *)source
                         nodes:(NSArray<PGElementNode *> *)nodes
                    screenSize:(CGSize)screenSize
                 triggerReason:(NSString * _Nullable * _Nullable)reason
{
    if(!PGScreenOCRSizeValid(screenSize))
    {
        if(reason) *reason = @"invalid_screen";
        return NO;
    }
    if([source isEqual:@"snapshot-outside"])
    {
        if(reason) *reason = @"excluded_source";
        return NO;
    }
    if([source isEqual:@"stub"])
    {
        double screenArea = screenSize.width * screenSize.height;
        CGRect contentBand = CGRectMake(screenSize.width * 0.08,
                                        screenSize.height * 0.15,
                                        screenSize.width * 0.84,
                                        screenSize.height * 0.70);
        double largestCanvasArea = 0;
        NSUInteger contentSemanticCount = 0;
        NSArray<NSString *> *needles = @[
            @"webview", @"flutterview", @"mtkview", @"eaglview",
            @"skview", @"glkview", @"unityview", @"metalview"
        ];
        for(PGElementNode *node in [PGElementNode flattenedNodes:nodes ?: @[]])
        {
            if(!node.visible || node.rect.width <= 0 || node.rect.height <= 0) continue;
            if(node.enabled != nil && !node.enabled.boolValue) continue;
            CGRect frame = CGRectMake(node.rect.left, node.rect.top, node.rect.width, node.rect.height);
            CGRect inter = CGRectIntersection(frame, contentBand);
            if(CGRectIsNull(inter) || CGRectIsEmpty(inter)) continue;
            NSString *type = node.type.lowercaseString ?: @"";
            NSString *rawType = node.rawType.lowercaseString ?: @"";
            BOOL isCanvas = NO;
            for(NSString *needle in needles)
            {
                if([type containsString:needle] || [rawType containsString:needle]) { isCanvas = YES; break; }
            }
            if(isCanvas)
            {
                double area = inter.size.width * inter.size.height;
                if(area > largestCanvasArea) largestCanvasArea = area;
            }
            else if((node.clickable || node.interactive) && (node.label.length > 0 || node.identifier.length > 0))
            {
                CGPoint center = CGPointMake(CGRectGetMidX(frame), CGRectGetMidY(frame));
                if(CGRectContainsPoint(contentBand, center)) contentSemanticCount += 1;
            }
        }
        if(screenArea > 0 && largestCanvasArea >= screenArea * 0.45 && contentSemanticCount <= 1)
        {
            if(reason) *reason = @"stub_heterogeneous_canvas";
            return YES;
        }
        if(reason) *reason = @"excluded_source";
        return NO;
    }
    if([source isEqual:@"screenshot"])
    {
        if(reason) *reason = @"screenshot_fallback";
        return YES;
    }
    NSUInteger semanticInteractive = 0;
    NSUInteger contentSemanticInteractive = 0;
    NSUInteger realControlCount = 0;
    BOOL hasLargeCanvas = NO;
    double screenArea = screenSize.width * screenSize.height;
    double interactiveArea = 0.0;
    CGRect contentBand = CGRectMake(screenSize.width * 0.08,
                                    screenSize.height * 0.15,
                                    screenSize.width * 0.84,
                                    screenSize.height * 0.70);
    for(PGElementNode *node in [PGElementNode flattenedNodes:nodes ?: @[]])
    {
        if(!node.visible || node.rect.width <= 0 || node.rect.height <= 0) continue;
        if(node.enabled != nil && !node.enabled.boolValue) continue;
        CGRect frame = CGRectMake(node.rect.left, node.rect.top, node.rect.width, node.rect.height);
        NSString *tLower = (node.type ?: @"").lowercaseString;
        if(!hasLargeCanvas && ([tLower containsString:@"webview"] || [tLower containsString:@"other"] || [tLower containsString:@"image"]))
        {
            CGRect inter = CGRectIntersection(frame, contentBand);
            if(!CGRectIsNull(inter) && !CGRectIsEmpty(inter) && (inter.size.width * inter.size.height) >= screenArea * 0.40)
            {
                hasLargeCanvas = YES;
            }
        }
        BOOL actionable = node.interactive || node.clickable;
        if(!actionable) continue;
        BOOL isDecorativeOrContainer = ([tLower isEqualToString:@"image"] ||
                                        [tLower isEqualToString:@"statictext"] ||
                                        [tLower isEqualToString:@"cell"] ||
                                        [tLower isEqualToString:@"other"]);
        if(!isDecorativeOrContainer)
        {
            realControlCount += 1;
        }
        BOOL hasSemantics = node.label.length > 0 || node.identifier.length > 0;
        if(hasSemantics)
        {
            semanticInteractive += 1;
            CGPoint center = CGPointMake(CGRectGetMidX(frame), CGRectGetMidY(frame));
            if(CGRectContainsPoint(contentBand, center))
            {
                contentSemanticInteractive += 1;
            }
            double area = (double)node.rect.width * (double)node.rect.height;
            if(area > 0 && area < screenArea * 0.85)
            {
                interactiveArea += area;
            }
        }
    }
    if(semanticInteractive <= 2 && interactiveArea < screenArea * 0.45)
    {
        if(reason) *reason = @"low_semantic_controls";
        return YES;
    }
    if(realControlCount == 0 && semanticInteractive <= 8)
    {
        // Screens exposing only decorative Images/Cells/StaticTexts (e.g. custom
        // onboarding CTAs drawn as rounded UIViews) have zero native buttons.
        if(reason) *reason = @"no_native_buttons";
        return YES;
    }
    if(hasLargeCanvas && contentSemanticInteractive == 0 && semanticInteractive <= 8 && interactiveArea < screenArea * 0.25)
    {
        if(reason) *reason = @"low_content_semantics";
        return YES;
    }
    if(reason) *reason = @"sufficient_semantics";
    return NO;
}

+ (PGElementRect)pointRectForNormalizedRect:(CGRect)normalized screenSize:(CGSize)screenSize
{
    if(!PGScreenOCRSizeValid(screenSize) || !PGScreenOCRNormalizedRectValid(normalized))
    {
        return (PGElementRect){0, 0, 0, 0};
    }
    double nx = fmax(0.0, fmin(1.0, normalized.origin.x));
    double ny = fmax(0.0, fmin(1.0, normalized.origin.y));
    double nw = fmax(0.0, fmin(1.0 - nx, normalized.size.width));
    double nh = fmax(0.0, fmin(1.0 - ny, normalized.size.height));
    NSInteger left = (NSInteger)llround(nx * screenSize.width);
    NSInteger top = (NSInteger)llround((1.0 - (ny + nh)) * screenSize.height);
    NSInteger width = (NSInteger)llround(nw * screenSize.width);
    NSInteger height = (NSInteger)llround(nh * screenSize.height);
    if(left < 0) left = 0;
    if(top < 0) top = 0;
    NSInteger maxW = (NSInteger)floor(screenSize.width) - left;
    NSInteger maxH = (NSInteger)floor(screenSize.height) - top;
    if(width > maxW) width = maxW;
    if(height > maxH) height = maxH;
    if(width <= 0 || height <= 0) return (PGElementRect){0, 0, 0, 0};
    return (PGElementRect){left, top, width, height};
}

+ (double)iouBetween:(PGElementRect)first and:(PGElementRect)second
{
    if(first.width <= 0 || first.height <= 0 || second.width <= 0 || second.height <= 0) return 0.0;
    NSInteger x1 = MAX(first.left, second.left);
    NSInteger y1 = MAX(first.top, second.top);
    NSInteger x2 = MIN(first.left + first.width, second.left + second.width);
    NSInteger y2 = MIN(first.top + first.height, second.top + second.height);
    if(x2 <= x1 || y2 <= y1) return 0.0;
    double inter = (double)(x2 - x1) * (double)(y2 - y1);
    double unionArea = (double)first.width * (double)first.height +
                       (double)second.width * (double)second.height - inter;
    return unionArea > 0.0 ? inter / unionArea : 0.0;
}

+ (NSString *)semanticCategoryForText:(nullable NSString *)text
{
    NSString *trimmed = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if(trimmed.length == 0) return @"content";
    NSString *lower = trimmed.lowercaseString;
    for(NSString *w in @[@"network error", @"something went wrong", @"failed to load", @"no internet", @"connection failed", @"unable to load", @"server error", @"404", @"502"])
    {
        if([lower containsString:w]) return @"error";
    }
    for(NSString *w in @[@"503", @"网络异常", @"加载失败", @"连接失败", @"出错了", @"无法连接", @"erreur réseau", @"impossible de charger"])
    {
        if([lower containsString:w]) return @"error";
    }
    for(NSString *w in @[@"retry", @"try again", @"reload", @"refresh", @"重试", @"重新加载", @"刷新", @"réessayer"])
    {
        if([lower containsString:w]) return @"retry";
    }
    for(NSString *w in PGLexicon.sharedLexicon.ocrDismissWords)
    {
        if(w.length > 0 && [lower containsString:w]) return @"dismiss";
    }
    if([PGOverlayRules textIsPurchase:trimmed] || [PGOverlayRules textHasPrice:trimmed])
    {
        return @"paywall";
    }
    for(NSString *w in @[@"sign in", @"log in", @"login", @"sign up", @"register", @"password", @"verification code", @"登录", @"注册"])
    {
        if([lower containsString:w]) return @"login";
    }
    if([lower containsString:@"验证码"] || [lower containsString:@"connexion"]) return @"login";
    for(NSString *w in PGLexicon.sharedLexicon.ocrActionHints)
    {
        if(w.length > 0 && [lower containsString:w]) return @"action";
    }
    return @"content";
}

+ (PGScreenOCRResult *)mergeOCRBoxes:(NSArray<PGScreenOCRBox *> *)boxes
                           intoNodes:(NSArray<PGElementNode *> *)nodes
                          screenSize:(CGSize)screenSize
                                gray:(NSData *)gray
                           pixelSize:(CGSize)pixelSize
{
    return [self mergeOCRBoxes:boxes intoNodes:nodes screenSize:screenSize gray:gray pixelSize:pixelSize
             minimumConfidence:PGScreenOCRDefaultMinConfidence maxBoxes:PGScreenOCRDefaultMaxBoxes];
}

+ (PGScreenOCRResult *)mergeOCRBoxes:(NSArray<PGScreenOCRBox *> *)boxes
                           intoNodes:(NSArray<PGElementNode *> *)nodes
                          screenSize:(CGSize)screenSize
                                gray:(NSData *)gray
                           pixelSize:(CGSize)pixelSize
                   minimumConfidence:(float)minConfidence
                            maxBoxes:(NSUInteger)maxBoxes
{
    PGScreenOCRResult *result = [[PGScreenOCRResult alloc] init];
    NSMutableArray<PGElementNode *> *cloned = [NSMutableArray arrayWithCapacity:nodes.count];
    for(PGElementNode *node in nodes ?: @[])
    {
        [cloned addObject:PGScreenOCRCloneNode(node)];
    }
    if(boxes.count == 0 || !PGScreenOCRSizeValid(screenSize))
    {
        result.nodes = cloned;
        return result;
    }
    NSArray<PGElementNode *> *flat = [PGElementNode flattenedNodes:cloned];
    NSMutableArray<PGElementNode *> *added = [NSMutableArray array];
    NSMutableDictionary<NSString *, NSNumber *> *categoryCounts = [NSMutableDictionary dictionary];
    NSMutableArray<NSString *> *errorTexts = [NSMutableArray array];
    double screenArea = screenSize.width * screenSize.height;
    NSUInteger recognized = 0;
    NSUInteger mergedLabels = 0;
    NSUInteger boxCap = maxBoxes > 0 ? maxBoxes : PGScreenOCRDefaultMaxBoxes;
    float confFloor = isfinite(minConfidence) && minConfidence >= 0.0f && minConfidence <= 1.0f ? minConfidence : PGScreenOCRDefaultMinConfidence;
    for(PGScreenOCRBox *box in boxes)
    {
        if(recognized >= boxCap) break;
        if(!isfinite(box.confidence) || box.confidence < confFloor || box.confidence > 1.0f) continue;
        NSString *trimmed = [box.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if(trimmed.length == 0 || trimmed.length > 80) continue;
        PGElementRect rect = [self pointRectForNormalizedRect:box.normalizedRect screenSize:screenSize];
        if(rect.width < 12 || rect.height < 8 || rect.height > 140) continue;
        recognized += 1;

        PGElementNode *bestOverlap = nil;
        double bestIoU = 0.0;
        BOOL duplicateActionable = NO;
        NSInteger cx = rect.left + rect.width / 2;
        NSInteger cy = rect.top + rect.height / 2;
        for(PGElementNode *existing in flat)
        {
            if(!existing.visible || existing.rect.width <= 0 || existing.rect.height <= 0) continue;
            double iou = [self iouBetween:rect and:existing.rect];
            if(iou > bestIoU)
            {
                bestIoU = iou;
                bestOverlap = existing;
            }
            if((existing.clickable || existing.interactive) &&
               existing.label.length > 0 &&
               cx >= existing.rect.left && cx <= existing.rect.left + existing.rect.width &&
               cy >= existing.rect.top && cy <= existing.rect.top + existing.rect.height &&
               (double)existing.rect.width * (double)existing.rect.height < screenArea * 0.20)
            {
                if([existing.label caseInsensitiveCompare:trimmed] == NSOrderedSame)
                {
                    duplicateActionable = YES;
                }
            }
        }

        if(bestOverlap != nil && bestIoU > PGScreenOCRIoUMergeThreshold)
        {
            if(bestOverlap.label.length == 0)
            {
                bestOverlap.label = trimmed;
                mergedLabels += 1;
            }
            continue;
        }
        if(duplicateActionable) continue;
        // Exclude top status bar and bottom home indicator bands.
        if(rect.top < 24 || rect.top + rect.height > (NSInteger)screenSize.height - 16) continue;
        if(rect.width < 16 || rect.height < 12) continue;
        if((double)rect.width * (double)rect.height > screenArea * 0.25) continue;
        if(trimmed.length > 48) continue;
        NSString *lower = trimmed.lowercaseString;
        if([PGLexicon.sharedLexicon.ocrNoiseWords containsObject:lower]) continue;
        BOOL avoidHit = NO;
        for(NSString *avoidWord in PGLexicon.sharedLexicon.ocrAvoidWords)
        {
            if(avoidWord.length > 0 && [lower containsString:avoidWord]) { avoidHit = YES; break; }
        }
        if(avoidHit) continue;

        NSString *category = [self semanticCategoryForText:trimmed];
        categoryCounts[category] = @(categoryCounts[category].unsignedIntegerValue + 1);
        if([category isEqualToString:@"error"] && errorTexts.count < 4 && ![errorTexts containsObject:trimmed])
        {
            [errorTexts addObject:trimmed];
        }

        // Deduplicate against already-added OCR nodes.
        BOOL overlapsAdded = NO;
        for(PGElementNode *prior in added)
        {
            if([self iouBetween:rect and:prior.rect] > PGScreenOCRIoUMergeThreshold)
            {
                overlapsAdded = YES;
                break;
            }
        }
        if(overlapsAdded) continue;

        BOOL shortOrActionable = trimmed.length <= 24 ||
            [category isEqualToString:@"retry"] ||
            [category isEqualToString:@"dismiss"] ||
            [category isEqualToString:@"action"];
        PGElementNode *candidate = [[PGElementNode alloc] init];
        // Short text (<= 24 chars) and explicit action/retry/dismiss cues stay
        // clickable ocr-buttons to preserve borderless button recall; longer
        // non-action text (25..48 chars) starts as StaticText so
        // PGVisualControlEvidence promotes it only when real button fill/capsule
        // contrast is present.
        candidate.type = shortOrActionable ? @"ocr-button" : @"StaticText";
        candidate.identifier = @"";
        candidate.label = trimmed;
        candidate.value = @"";
        candidate.controller = @"";
        candidate.path = [NSString stringWithFormat:@"ocr/%lu", (unsigned long)added.count];
        candidate.rect = rect;
        candidate.visible = YES;
        candidate.interactive = shortOrActionable;
        candidate.clickable = shortOrActionable;
        candidate.children = @[];
        candidate.visibility = [PGVisibilityEvidence evidenceFromFields:@{
            @"version": @1, @"basis": @"pixels", @"state": @"unknown"
        }];
        [added addObject:candidate];
    }

    // Demote wrapped multi-line prose paragraph stacks (>= 3 vertically adjacent
    // lines with aligned left edges and no action/dismiss hints) to non-clickable
    // StaticText so exploration does not waste taps on article/recipe body copy.
    if(added.count >= 3)
    {
        NSArray<NSString *> *actionHints = PGLexicon.sharedLexicon.ocrActionHints;
        NSArray<NSString *> *dismissWords = PGLexicon.sharedLexicon.ocrDismissWords;
        NSMutableIndexSet *paragraphIndices = [NSMutableIndexSet indexSet];
        for(NSUInteger i = 0; i < added.count; i++)
        {
            PGElementNode *a = added[i];
            NSUInteger neighbors = 0;
            for(NSUInteger j = 0; j < added.count; j++)
            {
                if(i == j) continue;
                PGElementNode *b = added[j];
                NSInteger dx = labs(a.rect.left - b.rect.left);
                NSInteger minH = MIN(a.rect.height, b.rect.height);
                NSInteger maxH = MAX(a.rect.height, b.rect.height);
                if(dx > 12 || minH <= 0 || maxH > minH * 1.5) continue;
                NSInteger gap = (b.rect.top >= a.rect.top)
                    ? (b.rect.top - (a.rect.top + a.rect.height))
                    : (a.rect.top - (b.rect.top + b.rect.height));
                if(gap >= -4 && gap <= maxH * 2 + 12) neighbors++;
            }
            if(neighbors >= 2)
            {
                NSString *lower = (a.label ?: @"").lowercaseString;
                BOOL isHint = NO;
                for(NSString *w in actionHints)
                    if(w.length > 0 && [lower containsString:w]) { isHint = YES; break; }
                for(NSString *w in dismissWords)
                    if(!isHint && w.length > 0 && [lower containsString:w]) { isHint = YES; break; }
                if(!isHint) [paragraphIndices addIndex:i];
            }
        }
        [paragraphIndices enumerateIndexesUsingBlock:^(NSUInteger idx, BOOL *stop) {
            PGElementNode *p = added[idx];
            p.type = @"StaticText";
            p.clickable = NO;
            p.interactive = NO;
        }];
    }

    if(added.count > 0 && gray != nil && pixelSize.width > 1 && pixelSize.height > 1)
    {
        // Let visual fill/capsule contrast corroborate longer StaticText OCR items.
        NSUInteger promoted = 0;
        NSArray<PGElementNode *> *evidenced = [PGVisualControlEvidence nodes:added
                                                                        gray:gray
                                                                       width:(NSInteger)pixelSize.width
                                                                      height:(NSInteger)pixelSize.height
                                                                  screenSize:screenSize
                                                                    promoted:&promoted];
        if(evidenced.count == added.count)
        {
            NSMutableArray<PGElementNode *> *promotedList = [evidenced mutableCopy];
            for(PGElementNode *n in promotedList)
            {
                if(n.clickable && n.interactive && [n.type isEqualToString:@"StaticText"])
                {
                    n.type = @"ocr-button";
                }
            }
            added = promotedList;
        }
    }

    [cloned addObjectsFromArray:added];
    result.nodes = cloned;
    result.recognizedCount = recognized;
    result.mergedLabels = mergedLabels;
    result.addedNodes = added.count;
    result.categoryCounts = [categoryCounts copy];
    result.errorTexts = [errorTexts copy];
    return result;
}

+ (NSArray<PGScreenOCRBox *> *)recognizeTextInImage:(CGImageRef)image
                                  minimumConfidence:(float)minimumConfidence
                                           maxBoxes:(NSUInteger)maxBoxes
{
    if(image == NULL || maxBoxes == 0) return @[];
    if(@available(iOS 13.0, macOS 10.15, *))
    {
        @try
        {
            VNRecognizeTextRequest *request = [[VNRecognizeTextRequest alloc] init];
            request.recognitionLevel = VNRequestTextRecognitionLevelAccurate;
            request.usesLanguageCorrection = NO;
            request.minimumTextHeight = 0.012f;
            if(@available(iOS 16.0, macOS 13.0, *))
            {
                request.automaticallyDetectsLanguage = YES;
            }
            VNImageRequestHandler *handler = [[VNImageRequestHandler alloc] initWithCGImage:image options:@{}];
            NSError *error = nil;
            if(![handler performRequests:@[request] error:&error] || error != nil)
            {
                return @[];
            }
            NSMutableArray<PGScreenOCRBox *> *boxes = [NSMutableArray array];
            for(VNRecognizedTextObservation *observation in request.results)
            {
                if(boxes.count >= maxBoxes) break;
                VNRecognizedText *top = [observation topCandidates:1].firstObject;
                if(top == nil || top.confidence < minimumConfidence || top.string.length == 0) continue;
                [boxes addObject:[PGScreenOCRBox boxWithText:top.string
                                                  confidence:top.confidence
                                              normalizedRect:observation.boundingBox]];
            }
            return boxes;
        }
        @catch(NSException *exception)
        {
            return @[];
        }
    }
    return @[];
}

- (PGScreenOCRResult *)augmentNodes:(NSArray<PGElementNode *> *)nodes
                             source:(NSString *)source
                              image:(CGImageRef)image
                               gray:(NSData *)gray
                          pixelSize:(CGSize)pixelSize
                         screenSize:(CGSize)screenSize
                        fingerprint:(uint64_t)fingerprint
{
    PGScreenOCRResult *noop = [[PGScreenOCRResult alloc] init];
    noop.nodes = nodes ?: @[];
    if(!self.enabled)
    {
        noop.triggerReason = @"disabled";
        return noop;
    }
    if(image == NULL && self.recognizer == nil)
    {
        noop.triggerReason = @"no_image";
        return noop;
    }
    NSString *reason = nil;
    BOOL forcedByStagnation = NO;
    if(![PGScreenOCR shouldTriggerForSource:source nodes:nodes screenSize:screenSize triggerReason:&reason])
    {
        BOOL excluded = [reason isEqual:@"excluded_source"] || [reason isEqual:@"invalid_screen"];
        if(!self.stagnationRetry || excluded)
        {
            _stepsSinceRun += 1;
            noop.triggerReason = reason ?: @"sufficient_semantics";
            return noop;
        }
        forcedByStagnation = YES;
        reason = @"stagnation_retry";
    }

    NSTimeInterval started = self.clock ? self.clock() : NSProcessInfo.processInfo.systemUptime;
    NSNumber *cacheKey = fingerprint != 0 ? @(fingerprint) : nil;
    NSArray<PGScreenOCRBox *> *cached = cacheKey != nil ? _cache[cacheKey] : nil;
    if(cached != nil)
    {
        PGScreenOCRResult *merged = [PGScreenOCR mergeOCRBoxes:cached intoNodes:nodes screenSize:screenSize gray:gray pixelSize:pixelSize
                                             minimumConfidence:self.minimumConfidence maxBoxes:self.maxBoxes];
        merged.triggered = YES;
        merged.cacheHit = YES;
        merged.triggerReason = reason ?: @"low_semantic_controls";
        NSTimeInterval ended = self.clock ? self.clock() : NSProcessInfo.processInfo.systemUptime;
        merged.durationMillis = MAX(0.0, (ended - started) * 1000.0);
        return merged;
    }

    if(!forcedByStagnation && _hasRunOnce && _stepsSinceRun < self.cooldownSteps)
    {
        _stepsSinceRun += 1;
        noop.triggerReason = @"cooldown";
        return noop;
    }

    NSArray<PGScreenOCRBox *> *boxes = self.recognizer != nil
        ? (self.recognizer(image) ?: @[])
        : [PGScreenOCR recognizeTextInImage:image minimumConfidence:self.minimumConfidence maxBoxes:self.maxBoxes];
    _hasRunOnce = YES;
    _stepsSinceRun = 0;

    if(cacheKey != nil)
    {
        _cache[cacheKey] = [boxes copy];
        [_cacheOrder removeObject:cacheKey];
        [_cacheOrder addObject:cacheKey];
        while(_cacheOrder.count > PGScreenOCRCacheLimit)
        {
            NSNumber *evict = _cacheOrder.firstObject;
            [_cacheOrder removeObjectAtIndex:0];
            if(evict != nil) [_cache removeObjectForKey:evict];
        }
    }

    PGScreenOCRResult *merged = [PGScreenOCR mergeOCRBoxes:boxes intoNodes:nodes screenSize:screenSize gray:gray pixelSize:pixelSize
                                         minimumConfidence:self.minimumConfidence maxBoxes:self.maxBoxes];
    merged.triggered = YES;
    merged.cacheHit = NO;
    merged.triggerReason = reason ?: @"low_semantic_controls";
    NSTimeInterval ended = self.clock ? self.clock() : NSProcessInfo.processInfo.systemUptime;
    merged.durationMillis = MAX(0.0, (ended - started) * 1000.0);
    return merged;
}

- (void)noteActionExecuted
{
    // A real injected action may transition to a new screen (e.g. page 2 of
    // an onboarding carousel); clear cooldown so the post-action frame is read.
    _stepsSinceRun = self.cooldownSteps;
}

- (void)resetCache
{
    [_cache removeAllObjects];
    [_cacheOrder removeAllObjects];
    _stepsSinceRun = 0;
    _hasRunOnce = NO;
}

@end
