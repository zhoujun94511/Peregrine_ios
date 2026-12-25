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
    id _visionModel; // VNCoreMLModel (unified V2 single-stage detector)
    BOOL _modelLoadAttempted;
    BOOL _skipStage2Classifier; // Auto-enabled when loaded detector is unified V2+ (> 8 classes)
    NSUInteger _stepsSinceUse;
    NSUInteger _cooldownRemaining;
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
    if(detections.count == 0 || screenSize.width < 2 || screenSize.height < 2) return res;

    NSArray<PGElementNode *> *existingFlat = [PGElementNode flattenedNodes:res.nodes];
    NSMutableArray<PGElementNode *> *merged = [res.nodes mutableCopy];
    NSMutableArray<PGElementNode *> *added = [NSMutableArray array];
    NSMutableArray<NSArray<NSNumber *> *> *blockedRects = [NSMutableArray array];
    NSMutableDictionary<NSString *, NSNumber *> *counts = [NSMutableDictionary dictionary];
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
    // Suppress unlabeled pixel segmentation holes that overlap blocked safety detections (purchase_cta / destructive_icon / ad_badge).
    if(blockedRects.count > 0 && merged.count > 0)
    {
        NSMutableArray<PGElementNode *> *filtered = [NSMutableArray arrayWithCapacity:merged.count];
        for(PGElementNode *node in merged)
        {
            BOOL isUnlabeledHole = node.label.length == 0 && node.value.length == 0 &&
                ([node.path hasPrefix:@"area-"] || [node.type hasPrefix:@"area-"]);
            BOOL suppressed = NO;
            if(isUnlabeledHole && node.rect.width > 0 && node.rect.height > 0)
            {
                CGPoint center = CGPointMake(node.rect.left + node.rect.width * 0.5, node.rect.top + node.rect.height * 0.5);
                for(NSArray<NSNumber *> *bv in blockedRects)
                {
                    PGElementRect bpt = (PGElementRect){bv[0].integerValue, bv[1].integerValue, bv[2].integerValue, bv[3].integerValue};
                    CGRect br = CGRectMake(bpt.left, bpt.top, bpt.width, bpt.height);
                    if(CGRectContainsPoint(br, center) || [PGScreenOCR iouBetween:node.rect and:bpt] >= 0.30)
                    {
                        suppressed = YES;
                        break;
                    }
                }
            }
            if(!suppressed) [filtered addObject:node];
        }
        merged = filtered;
    }
    res.nodes = [merged copy];
    res.addedNodes = added.count;
    res.classCounts = [counts copy];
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
            NSUInteger classCount = 0;
            if(@available(iOS 14.0, macOS 11.0, *))
            {
                classCount = mlModel.modelDescription.classLabels.count;
            }
            _skipStage2Classifier = (classCount > 8);
            if(_skipStage2Classifier)
            {
                if(self.classMinimumConfidences == nil)
                {
                    NSDictionary *creatorMeta = mlModel.modelDescription.metadata[MLModelCreatorDefinedKey];
                    NSString *rawThresholds = [creatorMeta isKindOfClass:[NSDictionary class]] ? creatorMeta[@"peregrine_class_thresholds"] : nil;
                    NSDictionary<NSString *, NSNumber *> *fromMeta = [PGVisualIconDetector parseClassThresholdsJSON:rawThresholds];
                    self.classMinimumConfidences = fromMeta ?: [PGVisualIconDetector defaultUnifiedClassMinimumConfidences];
                }
                if(self.adCloseMinimumConfidence >= 0.70f)
                {
                    self.adCloseMinimumConfidence = 0.40f;
                }
                NSLog(@"visual model loaded %@ (unified %lu classes; Stage-2 classifier disabled; per-class thresholds active)",
                      self.modelURL.lastPathComponent, (unsigned long)classCount);
            }
            else
            {
                NSLog(@"visual model loaded %@", self.modelURL.lastPathComponent);
            }
            return YES;
        } @catch (NSException *exception) {
            NSLog(@"visual model load exception %@", exception.reason ?: exception.name);
            return NO;
        }
    }
    return NO;
}

// A new action invalidates the short detection cooldown so the screen it produced is inspected promptly.
- (void)noteActionExecuted
{
    _cooldownRemaining = 0;
}

- (void)noteStepUnused
{
    if(_cooldownRemaining > 0) _cooldownRemaining--;
    if(_visionModel != nil && ++_stepsSinceUse >= self.idleUnloadSteps)
    {
        [self unloadModel];
    }
}

- (void)unloadModel
{
    _visionModel = nil;
    _modelLoadAttempted = NO;
    _skipStage2Classifier = NO;
    _stepsSinceUse = 0;
}

- (void)resetCache
{
    [_cache removeAllObjects];
    [_cacheOrder removeAllObjects];
    _cooldownRemaining = 0;
}

- (void)handleMemoryPressure
{
    BOOL wasLoaded = (_visionModel != nil);
    [self unloadModel];
    [self resetCache];
    _cooldownRemaining = MAX(_cooldownRemaining, (NSUInteger)12);
    if(wasLoaded)
    {
        NSLog(@"visual model unloaded due to memory pressure (cooldown 12 steps)");
    }
}

- (NSArray<PGVisualIconDetection *> *)runDetectionOnImage:(CGImageRef)image
{
    if(self.detector != nil)
    {
        return self.detector(image) ?: @[];
    }
    if(image == NULL || ![self ensureModelLoaded]) return @[];
    if(@available(iOS 12.0, macOS 10.14, *))
    {
        @try {
            VNCoreMLModel *vnModel = (VNCoreMLModel *)_visionModel;
            VNCoreMLRequest *request = [[VNCoreMLRequest alloc] initWithModel:vnModel];
            request.imageCropAndScaleOption = VNImageCropAndScaleOptionScaleFill;
            VNImageRequestHandler *handler = [[VNImageRequestHandler alloc] initWithCGImage:image options:@{}];
            NSError *error = nil;
            if(![handler performRequests:@[request] error:&error] || error != nil) return @[];
            static const NSUInteger kMaxPriorityDetections = 16;
            NSSet<NSString *> *priorityClasses = PGVisualPriorityClasses();
            NSMutableArray<PGVisualIconDetection *> *priorityFound = [NSMutableArray array];
            NSMutableArray<PGVisualIconDetection *> *generalFound = [NSMutableArray array];
            for(id obs in request.results)
            {
                if(priorityFound.count >= kMaxPriorityDetections && generalFound.count >= self.maxDetections) break;
                if(![obs isKindOfClass:[VNRecognizedObjectObservation class]]) continue;
                VNRecognizedObjectObservation *obj = (VNRecognizedObjectObservation *)obs;
                VNClassificationObservation *top = obj.labels.firstObject;
                if(top == nil) continue;
                NSString *cls = [top.identifier.lowercaseString stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
                BOOL isPriority = [priorityClasses containsObject:cls];
                if(isPriority)
                {
                    if(priorityFound.count >= kMaxPriorityDetections) continue;
                }
                else
                {
                    if(generalFound.count >= self.maxDetections) continue;
                }
                PGVisualIconDetection *det = [PGVisualIconDetection detectionWithLabel:top.identifier
                                                                            confidence:top.confidence
                                                                        normalizedRect:obj.boundingBox];
                if(isPriority)
                {
                    [priorityFound addObject:det];
                }
                else
                {
                    [generalFound addObject:det];
                }
            }
            if(priorityFound.count == 0) return generalFound;
            if(generalFound.count == 0) return priorityFound;
            return [priorityFound arrayByAddingObjectsFromArray:generalFound];
        } @catch (NSException *exception) {
            return @[];
        }
    }
    return @[];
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

    if(!self.enabled || !noop.modelAvailable)
    {
        if(_visionModel != nil && ++_stepsSinceUse >= self.idleUnloadSteps) [self unloadModel];
        return noop;
    }

    NSString *reason = nil;
    if(![PGVisualIconDetector shouldTriggerForSource:source nodes:nodes ocrAddedNodes:ocrAddedNodes screenSize:screenSize triggerReason:&reason])
    {
        if(_cooldownRemaining > 0) _cooldownRemaining--;
        if(_visionModel != nil && ++_stepsSinceUse >= self.idleUnloadSteps) [self unloadModel];
        return noop;
    }

    if(fingerprint != 0)
    {
        NSArray<PGVisualIconDetection *> *cached = _cache[@(fingerprint)];
        if(cached != nil)
        {
            [_cacheOrder removeObject:@(fingerprint)];
            [_cacheOrder addObject:@(fingerprint)];
            PGVisualIconResult *res = [PGVisualIconDetector mergeDetections:cached intoNodes:nodes screenSize:screenSize minimumConfidence:self.minimumConfidence classMinimumConfidences:self.classMinimumConfidences];
            res.triggered = YES;
            res.cacheHit = YES;
            res.modelAvailable = YES;
            res.triggerReason = reason ?: @"";
            _stepsSinceUse = 0;
            return res;
        }
    }

    if(_cooldownRemaining > 0)
    {
        _cooldownRemaining--;
        return noop;
    }
    if(image == NULL && self.detector == nil) return noop;
    // A model that cannot load must not be reported as available nor poison the cache with empty results.
    if(self.detector == nil && ![self ensureModelLoaded])
    {
        noop.modelAvailable = NO;
        return noop;
    }
    NSTimeInterval started = self.clock();
    NSArray<PGVisualIconDetection *> *detections = [self runDetectionOnImage:image];
    double elapsed = (self.clock() - started) * 1000.0;
    _stepsSinceUse = 0;
    _cooldownRemaining = self.cooldownSteps;

    if(fingerprint != 0)
    {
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

    PGVisualIconResult *res = [PGVisualIconDetector mergeDetections:detections intoNodes:nodes screenSize:screenSize minimumConfidence:self.minimumConfidence classMinimumConfidences:self.classMinimumConfidences];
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

- (PGElementNode *)adCloseNodeInImage:(CGImageRef)image screenSize:(CGSize)screenSize
{
    uint64_t fp = 0;
    if(image != NULL)
    {
        // Fast FNV-1a stride sample over raw CGImage bytes so repeated ad-wait frames hit cache.
        CFDataRef data = CGDataProviderCopyData(CGImageGetDataProvider(image));
        if(data != NULL)
        {
            const uint8_t *bytes = CFDataGetBytePtr(data);
            CFIndex len = CFDataGetLength(data);
            if(bytes != NULL && len > 0)
            {
                uint64_t h = 1469598103934665603ULL;
                CFIndex step = MAX((CFIndex)1, len / 256);
                for(CFIndex i = 0; i < len; i += step)
                {
                    h ^= bytes[i];
                    h *= 1099511628211ULL;
                }
                fp = h ? h : 1;
            }
            CFRelease(data);
        }
    }
    return [self adCloseNodeInImage:image screenSize:screenSize fingerprint:fp];
}

- (PGElementNode *)adCloseNodeInImage:(CGImageRef)image screenSize:(CGSize)screenSize fingerprint:(uint64_t)fingerprint
{
    if(!self.enabled || ![self isModelAvailable]) return nil;
    if(image == NULL && self.detector == nil) return nil;
    NSArray<PGVisualIconDetection *> *detections = nil;
    if(fingerprint != 0)
    {
        detections = _cache[@(fingerprint)];
    }
    if(detections == nil)
    {
        detections = [self runDetectionOnImage:image];
        [self cacheDetections:detections forFingerprint:fingerprint];
    }
    _stepsSinceUse = 0;
    return [PGVisualIconDetector adCloseNodeFromDetections:detections
                                                screenSize:screenSize
                                         minimumConfidence:self.adCloseMinimumConfidence];
}

@end
