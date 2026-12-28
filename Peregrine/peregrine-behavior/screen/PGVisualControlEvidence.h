#import "PGElementTree.h"
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN
// Some custom buttons expose only a StaticText accessibility element. Promote
// that existing identity only when this frame contains a contrasting, flat fill
// across most of its bounds. No new coordinates, words or app-specific rules.
@interface PGVisualControlEvidence : NSObject
+ (NSArray<PGElementNode *> *)nodes:(NSArray<PGElementNode *> *)nodes
                             gray:(nullable NSData *)gray
                            width:(NSInteger)width
                           height:(NSInteger)height
                       screenSize:(CGSize)screenSize
                         promoted:(nullable NSUInteger *)promoted;
@end
NS_ASSUME_NONNULL_END
