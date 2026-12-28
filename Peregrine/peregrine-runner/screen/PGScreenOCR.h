#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import "PGElementTree.h"

NS_ASSUME_NONNULL_BEGIN

// One recognized on-screen text box in Vision normalized coordinates (bottom-left origin).
@interface PGScreenOCRBox : NSObject
@property (nonatomic, copy) NSString *text;
@property (nonatomic, assign) float confidence;
@property (nonatomic, assign) CGRect normalizedRect;
+ (instancetype)boxWithText:(NSString *)text confidence:(float)confidence normalizedRect:(CGRect)normalizedRect;
@end

@interface PGScreenOCRResult : NSObject
@property (nonatomic, copy) NSArray<PGElementNode *> *nodes;
@property (nonatomic, assign) NSUInteger recognizedCount;
@property (nonatomic, assign) NSUInteger mergedLabels;
@property (nonatomic, assign) NSUInteger addedNodes;
@property (nonatomic, assign) double durationMillis;
@property (nonatomic, assign) BOOL cacheHit;
@property (nonatomic, assign) BOOL triggered;
@property (nonatomic, copy) NSString *triggerReason;
@property (nonatomic, copy) NSDictionary<NSString *, NSNumber *> *categoryCounts;
@property (nonatomic, copy) NSArray<NSString *> *errorTexts;
@end

// On-demand local Apple Vision OCR fallback for low-accessibility screens.
// Produces pixel-provenance labels/nodes only when accessibility semantics are
// absent or sparse, with fingerprint caching and cooldown throttling.
@interface PGScreenOCR : NSObject
@property (nonatomic, assign) BOOL enabled;
@property (nonatomic, assign) float minimumConfidence;
@property (nonatomic, assign) NSUInteger maxBoxes;
@property (nonatomic, assign) NSUInteger cooldownSteps;
@property (nonatomic, copy) NSTimeInterval (^clock)(void);
// Optional test seam replacing Vision invocation while exercising full cache/cooldown/fusion logic.
@property (nonatomic, copy, nullable) NSArray<PGScreenOCRBox *> * (^recognizer)(CGImageRef image);
// Set by the caller when the same screen has produced no change for several steps: OCR then runs even though the
// accessibility tree looks sufficient (custom-drawn CTAs next to a few native buttons are invisible to the tree).
@property (nonatomic, assign) BOOL stagnationRetry;

+ (BOOL)enabledFromEnvironment:(nullable NSDictionary<NSString *, NSString *> *)environment;

+ (BOOL)shouldTriggerForSource:(nullable NSString *)source
                         nodes:(nullable NSArray<PGElementNode *> *)nodes
                    screenSize:(CGSize)screenSize
                 triggerReason:(NSString * _Nullable * _Nullable)reason;

+ (PGElementRect)pointRectForNormalizedRect:(CGRect)normalized screenSize:(CGSize)screenSize;
+ (double)iouBetween:(PGElementRect)first and:(PGElementRect)second;
+ (NSString *)semanticCategoryForText:(nullable NSString *)text;

+ (PGScreenOCRResult *)mergeOCRBoxes:(nullable NSArray<PGScreenOCRBox *> *)boxes
                           intoNodes:(nullable NSArray<PGElementNode *> *)nodes
                          screenSize:(CGSize)screenSize
                                gray:(nullable NSData *)gray
                           pixelSize:(CGSize)pixelSize;

+ (NSArray<PGScreenOCRBox *> *)recognizeTextInImage:(nullable CGImageRef)image
                                  minimumConfidence:(float)minimumConfidence
                                           maxBoxes:(NSUInteger)maxBoxes;

- (PGScreenOCRResult *)augmentNodes:(nullable NSArray<PGElementNode *> *)nodes
                             source:(nullable NSString *)source
                              image:(nullable CGImageRef)image
                               gray:(nullable NSData *)gray
                          pixelSize:(CGSize)pixelSize
                         screenSize:(CGSize)screenSize
                        fingerprint:(uint64_t)fingerprint;

- (void)noteActionExecuted;
- (void)resetCache;
@end

NS_ASSUME_NONNULL_END
