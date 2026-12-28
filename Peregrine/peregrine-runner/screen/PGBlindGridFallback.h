#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import "PGElementTree.h"
#import "PGOperate.h"

@class PGEventLog;

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT const NSInteger PGBlindGridColumns;
FOUNDATION_EXPORT const NSInteger PGBlindGridRows;
FOUNDATION_EXPORT const NSInteger PGBlindGridZoneCount;
FOUNDATION_EXPORT const NSInteger PGBlindGridThumbWidth;
FOUNDATION_EXPORT const NSInteger PGBlindGridThumbHeight;

// Pure-local safe 3x5 touch grid with 32x18 before/after grayscale visual-delta
// verification for zero-text canvas / game screens when both AX and Vision OCR
// find no actionable semantics.
@interface PGBlindGridFallback : NSObject
@property (nonatomic, assign) BOOL enabled;
@property (nonatomic, strong, nullable) PGEventLog *eventLog;
@property (nonatomic, assign, readonly) NSInteger staticSceneStrikes;

+ (BOOL)enabledFromEnvironment:(nullable NSDictionary<NSString *, NSString *> *)environment;

+ (nullable NSData *)downsampleGray:(nullable NSData *)gray
                              width:(NSInteger)width
                             height:(NSInteger)height;

+ (NSInteger)visualDeltaPermilleBetween:(nullable NSData *)before
                                    and:(nullable NSData *)after;

+ (NSInteger)blackPermilleInThumbnail:(nullable NSData *)thumbnail;

+ (BOOL)shouldActivateForSource:(nullable NSString *)source
                          nodes:(nullable NSArray<PGElementNode *> *)nodes
                  ocrAddedNodes:(NSUInteger)ocrAddedNodes
                     screenSize:(CGSize)screenSize;

// Detects "semi-blind" heterogeneous screens (e.g. native nav/tab chrome framing
// a large opaque WKWebView/Flutter/game canvas covering >= 45% of screen area
// with <= 1 labeled semantic control inside the main content band). Returns the
// bounded content-area rectangle to confine grid taps, or CGRectZero otherwise.
+ (CGRect)semiBlindContentRectForSource:(nullable NSString *)source
                                  nodes:(nullable NSArray<PGElementNode *> *)nodes
                          ocrAddedNodes:(NSUInteger)ocrAddedNodes
                             screenSize:(CGSize)screenSize;

// Detects an embedded heterogeneous canvas (WKWebView/FlutterView/MTKView/EAGLView/SKView/GLKView)
// inside a Stub tree covering >= 45% of screen area with <= 1 labeled interactive control.
+ (CGRect)stubHeterogeneousContentRectInNodes:(nullable NSArray<PGElementNode *> *)nodes
                                   screenSize:(CGSize)screenSize;

+ (PGElementRect)rectForZone:(NSInteger)zoneIndex screenSize:(CGSize)screenSize;
+ (PGElementRect)rectForZone:(NSInteger)zoneIndex inContentRect:(CGRect)contentRect;

- (BOOL)isZone:(NSInteger)zoneIndex blockedForScene:(NSString *)sceneKey;

- (nullable PGOperate *)proposeOperateForSceneKey:(NSString *)sceneKey
                                            nodes:(nullable NSArray<PGElementNode *> *)nodes
                                    ocrAddedNodes:(NSUInteger)ocrAddedNodes
                                           source:(nullable NSString *)source
                                       screenSize:(CGSize)screenSize
                                             gray:(nullable NSData *)gray
                                        pixelSize:(CGSize)pixelSize;

- (void)verifyOutcomeForeground:(BOOL)foreground
                        outside:(BOOL)outside
                   specialScene:(BOOL)specialScene
                      afterGray:(nullable NSData *)afterGray
                      pixelSize:(CGSize)pixelSize;

- (void)reset;
@end

NS_ASSUME_NONNULL_END
