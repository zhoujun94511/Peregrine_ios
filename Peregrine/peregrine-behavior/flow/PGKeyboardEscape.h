#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import "PGElementTree.h"
#import "PGOperate.h"

NS_ASSUME_NONNULL_BEGIN

// Controlled soft-keyboard dismissal escape for forms/inputs whose keyboard
// hides bottom CTAs and exposes no Return/Search/Done submit key.
// Pure behavior component (Foundation + CoreGraphics only).
@interface PGKeyboardEscape : NSObject
@property (nonatomic, assign, readonly) NSUInteger consecutiveKeyboardSteps;
- (nullable PGOperate *)operateForNodes:(NSArray<PGElementNode *> *)nodes
                            fingerprint:(uint64_t)fingerprint
                        keyboardVisible:(BOOL)keyboardVisible
                           keyboardTopY:(CGFloat)keyboardTopY
                      keyboardHasSubmit:(BOOL)keyboardHasSubmit
                             screenSize:(CGSize)screenSize;
- (void)reset;
@end

NS_ASSUME_NONNULL_END
