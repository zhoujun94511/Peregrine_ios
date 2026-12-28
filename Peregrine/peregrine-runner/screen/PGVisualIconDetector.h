#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import "PGElementTree.h"

NS_ASSUME_NONNULL_BEGIN

// One detected UI icon box in Vision normalized coordinates (bottom-left origin).
@interface PGVisualIconDetection : NSObject
@property (nonatomic, copy) NSString *label;
@property (nonatomic, assign) float confidence;
@property (nonatomic, assign) CGRect normalizedRect;
+ (instancetype)detectionWithLabel:(NSString *)label
                        confidence:(float)confidence
                    normalizedRect:(CGRect)normalizedRect;
@end

@interface PGVisualIconResult : NSObject
@property (nonatomic, copy) NSArray<PGElementNode *> *nodes;
@property (nonatomic, assign) NSUInteger detectedCount;
@property (nonatomic, assign) NSUInteger addedNodes;
@property (nonatomic, assign) double durationMillis;
@property (nonatomic, assign) BOOL cacheHit;
@property (nonatomic, assign) BOOL triggered;
@property (nonatomic, assign) BOOL modelAvailable;
@property (nonatomic, copy) NSString *triggerReason;
@property (nonatomic, copy) NSDictionary<NSString *, NSNumber *> *classCounts;
// Normalized top-left detections (including blocked safety classes like ad_badge / purchase_cta)
// for read-only overlay classification without exposing blocked classes as clickable nodes.
@property (nonatomic, copy) NSArray<NSDictionary<NSString *, id> *> *visualEvidence;
@end

// On-demand CoreML + Vision UI icon / ad-close detector for games, custom-rendered
// canvases, and heavy-ad screens. Zero-overhead on AX-rich native screens:
// - Never loads MLModel until first triggered on a sparse/screenshot/ad frame.
// - Gracefully no-ops when no compiled .mlmodelc bundle is present.
// - Strictly preserves pixel provenance and IoU deduplication against AX/OCR nodes.
@interface PGVisualIconDetector : NSObject
@property (nonatomic, assign) BOOL enabled;
@property (nonatomic, assign) float minimumConfidence;
@property (nonatomic, assign) float adCloseMinimumConfidence;
// Optional per-class confidence overrides (e.g., Focal-Loss calibrated thresholds for unified V2+ models).
@property (nonatomic, copy, nullable) NSDictionary<NSString *, NSNumber *> *classMinimumConfidences;
@property (nonatomic, assign) NSUInteger maxDetections;
@property (nonatomic, assign) NSUInteger cooldownSteps;
@property (nonatomic, assign) NSUInteger idleUnloadSteps;
@property (nonatomic, strong, nullable) NSURL *modelURL;
@property (nonatomic, copy) NSTimeInterval (^clock)(void);
// Optional test seam replacing CoreML/Vision invocation while exercising full
// gating, IoU deduplication, safety filtering, and cache/cooldown logic.
@property (nonatomic, copy, nullable) NSArray<PGVisualIconDetection *> * _Nullable (^detector)(CGImageRef _Nullable image);

+ (BOOL)enabledFromEnvironment:(nullable NSDictionary<NSString *, NSString *> *)environment;
+ (nullable NSURL *)modelURLFromEnvironment:(nullable NSDictionary<NSString *, NSString *> *)environment;
+ (nullable NSURL *)defaultBundledModelURL;

// Shared default detector used by PGAdVisualClose fallback (optional, nil unless configured).
+ (nullable PGVisualIconDetector *)sharedAdCloseDetector;
+ (void)setSharedAdCloseDetector:(nullable PGVisualIconDetector *)detector;

+ (BOOL)shouldTriggerForSource:(nullable NSString *)source
                         nodes:(nullable NSArray<PGElementNode *> *)nodes
                 ocrAddedNodes:(NSUInteger)ocrAddedNodes
                    screenSize:(CGSize)screenSize
                 triggerReason:(NSString * _Nullable * _Nullable)reason;

+ (NSDictionary<NSString *, NSNumber *> *)defaultUnifiedClassMinimumConfidences;

+ (PGVisualIconResult *)mergeDetections:(nullable NSArray<PGVisualIconDetection *> *)detections
                              intoNodes:(nullable NSArray<PGElementNode *> *)nodes
                             screenSize:(CGSize)screenSize
                      minimumConfidence:(float)minimumConfidence;

+ (PGVisualIconResult *)mergeDetections:(nullable NSArray<PGVisualIconDetection *> *)detections
                              intoNodes:(nullable NSArray<PGElementNode *> *)nodes
                             screenSize:(CGSize)screenSize
                      minimumConfidence:(float)minimumConfidence
                classMinimumConfidences:(nullable NSDictionary<NSString *, NSNumber *> *)classMinimumConfidences;

// Dedicated ad-close visual evidence only (top corners, close_icon / skip_icon, high confidence).
+ (nullable PGElementNode *)adCloseNodeFromDetections:(nullable NSArray<PGVisualIconDetection *> *)detections
                                           screenSize:(CGSize)screenSize
                                    minimumConfidence:(float)minimumConfidence;

- (BOOL)isModelAvailable;
- (void)noteActionExecuted;
- (void)noteStepUnused;
- (void)unloadModel;
- (void)resetCache;
- (void)handleMemoryPressure;

- (PGVisualIconResult *)augmentNodes:(nullable NSArray<PGElementNode *> *)nodes
                              source:(nullable NSString *)source
                               image:(nullable CGImageRef)image
                          screenSize:(CGSize)screenSize
                         fingerprint:(uint64_t)fingerprint
                       ocrAddedNodes:(NSUInteger)ocrAddedNodes;

- (nullable PGElementNode *)adCloseNodeInImage:(nullable CGImageRef)image
                                    screenSize:(CGSize)screenSize;
- (nullable PGElementNode *)adCloseNodeInImage:(nullable CGImageRef)image
                                    screenSize:(CGSize)screenSize
                                   fingerprint:(uint64_t)fingerprint;
@end

NS_ASSUME_NONNULL_END
