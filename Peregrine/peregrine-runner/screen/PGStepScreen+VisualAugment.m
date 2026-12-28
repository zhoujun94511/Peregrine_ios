#import "PGStepScreen+VisualAugment.h"
#import "PGScreenGrab.h"
#import "PGScreenOCR.h"
#import "PGVisualIconDetector.h"
#import "PGVisualFingerprint.h"
#import "PGEventLog.h"
#import <TargetConditionals.h>
#if TARGET_OS_IPHONE
#import <UIKit/UIKit.h>
#endif

@interface PGStepScreen ()
- (NSArray<PGElementNode *> *)pointNodesClearOfExcluded:(NSArray<PGElementNode *> *)nodes;
- (NSArray<PGElementNode *> *)operableSnapshotNodes:(NSArray<PGElementNode *> *)nodes;
@end

@implementation PGStepScreen (VisualAugment)

- (BOOL)adoptPixelFallbackForEmptyHierarchyWithSegmentation:(PGSegmentation *)segmentation
{
    if(!self.axSkipped)
    {
        _emptyHierarchyStreak += 1;
        NSUInteger requiredStreak = _pixelFallbackSeen ? PGPixelFallbackReentryEmptyStreak : PGPixelFallbackEmptyStreak;
        if(_emptyHierarchyStreak < requiredStreak) return NO;
    }
    UIImage *img = [self ensureScreenshot];
    if(img == nil) return NO;
    NSInteger pw = 0, ph = 0;
    NSData *gray = [PGScreenGrab grayDataFromImage:img width:&pw height:&ph];
    if(gray == nil || pw < 2 || ph < 2) return NO;
    NSString *previousSource = self.source;
    uint64_t previousFingerprint = self.fingerprint;
    CGSize previousPixelSize = self.pixelSize;
    uint64_t fingerprint = [PGScreenGrab hashGray:gray.bytes width:pw height:ph];
    if(fingerprint != 0 && self.visualFingerprint != nil && self.visualFingerprint.enabled)
    {
        CGImageRef cgImg = NULL;
#if TARGET_OS_IPHONE
        cgImg = img.CGImage;
#endif
        BOOL matched = NO;
        float dist = -1.0f;
        double fpMs = 0.0;
        fingerprint = [self.visualFingerprint canonicalFingerprintForImage:cgImg
                                                            rawFingerprint:fingerprint
                                                           matchedExisting:&matched
                                                                  distance:&dist
                                                            durationMillis:&fpMs];
        if(matched)
        {
            [self.eventLog recordEventType:@"visual_fingerprint_cluster" fields:@{
                @"observation_id": self.observationID ?: @"",
                @"canonical": @(fingerprint),
                @"distance": @(dist),
                @"duration_ms": @(fpMs)
            }];
        }
    }
    _stepGray = gray;
    self.pixelSize = CGSizeMake(pw, ph);
    [self syncScreenSizeOrientationWithPixelSize:self.pixelSize];
    if(fingerprint != 0) self.fingerprint = fingerprint;
    self.source = @"screenshot";
    self.usePoints = NO;
    NSArray<PGElementNode *> *holes = segmentation != nil
        ? [PGScreenGrab nodesFromGray:gray.bytes width:pw height:ph segmentation:segmentation] : @[];
    NSInteger statusBarLimitPx = (NSInteger)llround((double)ph * (pw > ph ? 0.04 : 0.065));
    NSInteger homeIndicatorTopPx = (NSInteger)llround((double)ph * 0.965);
    double scaleX = self.screenSize.width > 1 ? (double)pw / self.screenSize.width : 1.0;
    double scaleY = self.screenSize.height > 1 ? (double)ph / self.screenSize.height : 1.0;
    NSInteger minDimPx = (NSInteger)llround(12.0 * fmin(scaleX, scaleY));
    NSMutableArray<PGElementNode *> *kept = [NSMutableArray arrayWithCapacity:holes.count];
    for(PGElementNode *h in holes)
    {
        if(h.rect.top + h.rect.height <= statusBarLimitPx) continue;
        // Exclude iOS bottom Home Indicator band and tiny sub-12pt noise specks (e.g. 11x8 at y=924).
        if(h.rect.top >= homeIndicatorTopPx) continue;
        if(h.rect.width < minDimPx && h.rect.height < minDimPx) continue;
        [kept addObject:h];
    }
    self.nodes = kept;
    self.pixelNodes = kept;
    [self applyScreenOCRIfNeededWithGray:gray pixelSize:self.pixelSize fingerprint:self.fingerprint];
    [self applyVisualIconDetectorIfNeededWithPixelSize:self.pixelSize fingerprint:self.fingerprint];
    if(self.nodes.count == 0)
    {
        self.source = previousSource;
        self.fingerprint = previousFingerprint;
        self.pixelSize = previousPixelSize;
        return NO;
    }
    self.pixelNodes = self.nodes;
    self.hierarchyInspected = !self.axSkipped;
    self.hierarchyUnread = NO;
    self.outside = NO;
    self.pixelFallback = YES;
    if(!self.axSkipped) _pixelFallbackSeen = YES;
    [self.eventLog recordEventType:@"observation_pixel_fallback" fields:@{
        @"observation_id": self.observationID ?: @"",
        @"reason": @"empty_hierarchy",
        @"nodes": @(self.nodes.count)}];
    return YES;
}

- (void)advanceOCRStagnationForFingerprint:(uint64_t)fingerprint
{
    if(fingerprint != 0 && fingerprint == _ocrStagnationFingerprint) _ocrStagnationCount += 1;
    else { _ocrStagnationFingerprint = fingerprint; _ocrStagnationCount = 0; }
    // Keep stagnationRetry active on every subsequent stagnant capture once threshold is reached:
    // PGScreenOCR hits its 0ms fingerprint cache, and PGTargetReadiness needs >= 2 consecutive
    // observations of an OCR button to confirm and click it (pulsing 1-in-6 caused the nodes to vanish
    // on the confirmation step and cancel every OCR click).
    _ocrStagnationDue = _ocrStagnationCount >= 6;
}

- (void)applyScreenOCRIfNeededWithGray:(NSData *)gray pixelSize:(CGSize)pixelSize fingerprint:(uint64_t)fingerprint
{
    if(self.screenOCR == nil || self.outside) return;
    CGImageRef cgImage = NULL;
#if TARGET_OS_IPHONE
    cgImage = self.image.CGImage;
#endif
    if(cgImage == NULL && self.screenOCR.recognizer == nil) return;
    BOOL convertFromPixels = (!self.usePoints && pixelSize.width >= 2 && pixelSize.height >= 2 && self.screenSize.width >= 2 && self.screenSize.height >= 2);
    NSArray<PGElementNode *> *inputNodes = convertFromPixels
        ? PGScaleNodeList(self.nodes, pixelSize, self.screenSize)
        : self.nodes;
    // The same fingerprint for several consecutive captures means the actions are not changing the screen. Native
    // controls may then be hiding the real CTA (e.g. a custom-drawn "Skip"): force one OCR read every 6th repeat.
    if(!_ocrStagnationAdvanced) [self advanceOCRStagnationForFingerprint:fingerprint];
    _ocrStagnationAdvanced = NO;
    self.screenOCR.stagnationRetry = _ocrStagnationDue;
    PGScreenOCRResult *result = [self.screenOCR augmentNodes:inputNodes
                                                      source:self.source
                                                       image:cgImage
                                                        gray:gray
                                                   pixelSize:pixelSize
                                                  screenSize:self.screenSize
                                                 fingerprint:fingerprint];
    self.screenOCR.stagnationRetry = NO;
    if(!result.triggered) return;
    _lastOCRAugmented = YES;
    _lastOCRAddedNodes = result.addedNodes;
    if(result.mergedLabels > 0 || result.addedNodes > 0)
    {
        BOOL hadExplorationNodes = (_explorationNodes != nil);
        NSArray<PGElementNode *> *filteredPointNodes = [self pointNodesClearOfExcluded:result.nodes];
        if(convertFromPixels)
        {
            self.nodes = PGScaleNodeList(filteredPointNodes, self.screenSize, pixelSize);
            self.pixelNodes = self.nodes;
        }
        else
        {
            self.nodes = filteredPointNodes;
            if(self.usePoints && hadExplorationNodes)
            {
                NSArray<PGElementNode *> *operable = [self operableSnapshotNodes:self.nodes];
                if(operable.count > 0) _explorationNodes = [operable copy];
            }
        }
    }
    [self.eventLog recordEventType:@"observation_ocr" fields:@{
        @"observation_id": self.observationID ?: @"",
        @"source": self.source ?: @"unknown",
        @"trigger_reason": result.triggerReason ?: @"",
        @"duration_ms": @((NSInteger)llround(result.durationMillis)),
        @"recognized_count": @(result.recognizedCount),
        @"merged_labels": @(result.mergedLabels),
        @"added_nodes": @(result.addedNodes),
        @"cache_hit": @(result.cacheHit),
        @"fingerprint": @(fingerprint),
        @"categories": result.categoryCounts ?: @{},
        @"error_texts": result.errorTexts ?: @[]
    }];
    if(result.errorTexts.count > 0)
    {
        [self.eventLog recordEventType:@"ocr_error_surface" fields:@{
            @"observation_id": self.observationID ?: @"",
            @"activity": self.activity ?: @"",
            @"source": self.source ?: @"unknown",
            @"error_texts": result.errorTexts
        }];
    }
}

- (void)syncScreenSizeOrientationWithPixelSize:(CGSize)pixelSize
{
    if(pixelSize.width >= 2 && pixelSize.height >= 2 && self.screenSize.width >= 2 && self.screenSize.height >= 2)
    {
        BOOL pxLandscape = pixelSize.width > pixelSize.height;
        BOOL ptLandscape = self.screenSize.width > self.screenSize.height;
        if(pxLandscape != ptLandscape)
        {
            self.screenSize = CGSizeMake(self.screenSize.height, self.screenSize.width);
            _cachedScreenSize = self.screenSize;
        }
    }
}

- (void)applyVisualIconDetectorIfNeededWithPixelSize:(CGSize)pixelSize fingerprint:(uint64_t)fingerprint
{
    _lastVisualDetectorAugmented = NO;
    _lastVisualDetectorAddedNodes = 0;
    if(self.visualDetector == nil || self.outside) return;
    if(!self.visualDetector.enabled || ![self.visualDetector isModelAvailable]) return;
    [self syncScreenSizeOrientationWithPixelSize:pixelSize];
    BOOL convertFromPixels = (!self.usePoints && pixelSize.width >= 2 && pixelSize.height >= 2 && self.screenSize.width >= 2 && self.screenSize.height >= 2);
    NSArray<PGElementNode *> *inputNodes = convertFromPixels
        ? PGScaleNodeList(self.nodes, pixelSize, self.screenSize)
        : self.nodes;
    if(![PGVisualIconDetector shouldTriggerForSource:self.source nodes:inputNodes ocrAddedNodes:_lastOCRAddedNodes screenSize:self.screenSize triggerReason:NULL])
    {
        [self.visualDetector noteStepUnused];
        return;
    }
    CGImageRef cgImage = NULL;
#if TARGET_OS_IPHONE
    if(self.image == nil) (void)[self ensureScreenshot];
    cgImage = self.image.CGImage;
#endif
    if(cgImage == NULL && self.visualDetector.detector == nil) return;
    PGVisualIconResult *result = [self.visualDetector augmentNodes:inputNodes
                                                            source:self.source
                                                             image:cgImage
                                                        screenSize:self.screenSize
                                                       fingerprint:fingerprint
                                                     ocrAddedNodes:_lastOCRAddedNodes];
    if(!result.triggered) return;
    _lastVisualDetectorAugmented = YES;
    _lastVisualDetectorAddedNodes = result.addedNodes;
    self.visualEvidence = result.visualEvidence ?: @[];
    if(result.addedNodes > 0)
    {
        BOOL hadExplorationNodes = (_explorationNodes != nil);
        NSArray<PGElementNode *> *filteredPointNodes = [self pointNodesClearOfExcluded:result.nodes];
        if(convertFromPixels)
        {
            self.nodes = PGScaleNodeList(filteredPointNodes, self.screenSize, pixelSize);
            self.pixelNodes = self.nodes;
        }
        else
        {
            self.nodes = filteredPointNodes;
            if(self.usePoints && hadExplorationNodes)
            {
                NSArray<PGElementNode *> *operable = [self operableSnapshotNodes:self.nodes];
                if(operable.count > 0) _explorationNodes = [operable copy];
            }
        }
    }
    [self.eventLog recordEventType:@"observation_visual_detector" fields:@{
        @"observation_id": self.observationID ?: @"",
        @"source": self.source ?: @"unknown",
        @"orientation": (self.screenSize.width > self.screenSize.height ? @"landscape" : @"portrait"),
        @"trigger_reason": result.triggerReason ?: @"",
        @"duration_ms": @((NSInteger)llround(result.durationMillis)),
        @"detected_count": @(result.detectedCount),
        @"added_nodes": @(result.addedNodes),
        @"cache_hit": @(result.cacheHit),
        @"model_available": @(result.modelAvailable),
        @"fingerprint": @(fingerprint),
        @"classes": result.classCounts ?: @{}
    }];
}


@end
