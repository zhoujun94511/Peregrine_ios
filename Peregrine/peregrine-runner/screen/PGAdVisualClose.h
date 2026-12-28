#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import "PGElementTree.h"

NS_ASSUME_NONNULL_BEGIN

// Dedicated ad-exit evidence only. This does not authorize an ordinary explorer
// action or prove enabled/hit-test state. No guessed corners or line-wide taps.
@interface PGAdVisualClose : NSObject
+ (nullable PGElementNode *)nodeInImage:(CGImageRef _Nullable)image screenSize:(CGSize)size;
// Full-image Vision normalized coordinates, origin at bottom left; glyph is the terminal
// X/× range of this exact line. Returned rect contains that glyph in points.
+ (nullable PGElementNode *)nodeForText:(NSString *)text confidence:(float)confidence
                           lineBounds:(CGRect)line glyphBounds:(CGRect)glyph screenSize:(CGSize)size;
@end

NS_ASSUME_NONNULL_END
