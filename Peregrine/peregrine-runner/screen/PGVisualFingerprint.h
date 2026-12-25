#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

// Zero-weight semantic visual fingerprint backed by Apple Vision's built-in
// VNGenerateImageFeaturePrintRequest. Used on-demand on visual-fallback /
// sparse-AX / game / ad screens to distinguish genuine page transitions from
// localized animations, banners, or countdown tickers.
@interface PGVisualFingerprint : NSObject
@property (nonatomic, assign) BOOL enabled;
// Cosine distance <= sameSceneThreshold indicates the same visual scene.
@property (nonatomic, assign) float sameSceneThreshold;
// Optional test seam replacing Vision invocation while exercising distance/cache logic.
@property (nonatomic, copy, nullable) NSData * _Nullable (^featureExtractor)(CGImageRef _Nullable image);

+ (BOOL)enabledFromEnvironment:(nullable NSDictionary<NSString *, NSString *> *)environment;

// Extracts float32 feature vector bytes via Vision VNGenerateImageFeaturePrintRequest.
+ (nullable NSData *)featurePrintDataForImage:(nullable CGImageRef)image;

// Computes normalized cosine distance in [0.0, 2.0] between two float32 vectors.
// Returns -1.0f if either input is invalid or dimensions mismatch.
+ (float)cosineDistanceBetween:(nullable NSData *)first and:(nullable NSData *)second;

// Extracts (or retrieves cached by pixel fingerprint) the feature vector for image.
- (nullable NSData *)featureVectorForImage:(nullable CGImageRef)image
                               fingerprint:(uint64_t)fingerprint
                                  cacheHit:(BOOL * _Nullable)cacheHit
                            durationMillis:(double * _Nullable)durationMillis;

- (BOOL)isSameSceneBetween:(nullable NSData *)first
                       and:(nullable NSData *)second
                  distance:(float * _Nullable)distance;

// Clusters visually equivalent frames (e.g., animated game backgrounds or rotating banners)
// onto a single canonical fingerprint using cosine distance <= sameSceneThreshold.
- (uint64_t)canonicalFingerprintForImage:(nullable CGImageRef)image
                          rawFingerprint:(uint64_t)rawFingerprint
                         matchedExisting:(BOOL * _Nullable)matchedExisting
                                distance:(float * _Nullable)distance
                          durationMillis:(double * _Nullable)durationMillis;

- (void)resetCache;
@end

NS_ASSUME_NONNULL_END
