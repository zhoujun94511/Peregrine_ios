#import "PGStepScreen.h"

NS_ASSUME_NONNULL_BEGIN

static const NSUInteger PGPixelFallbackEmptyStreak = 10;
static const NSUInteger PGPixelFallbackReentryEmptyStreak = 3;

NSArray<PGElementNode *> *PGScaleNodeList(NSArray<PGElementNode *> *nodes, CGSize fromSize, CGSize toSize);

@interface PGStepScreen (VisualAugment)
- (BOOL)adoptPixelFallbackForEmptyHierarchyWithSegmentation:(PGSegmentation *)segmentation;
- (void)advanceOCRStagnationForFingerprint:(uint64_t)fingerprint;
- (void)applyScreenOCRIfNeededWithGray:(nullable NSData *)gray pixelSize:(CGSize)pixelSize fingerprint:(uint64_t)fingerprint;
- (void)syncScreenSizeOrientationWithPixelSize:(CGSize)pixelSize;
- (void)applyVisualIconDetectorIfNeededWithPixelSize:(CGSize)pixelSize fingerprint:(uint64_t)fingerprint;
@end

NS_ASSUME_NONNULL_END
