#import <Foundation/Foundation.h>
#if TARGET_OS_IPHONE
#import <UIKit/UIKit.h>
#else
#import "PGFakeUIKit.h"
#endif

NS_ASSUME_NONNULL_BEGIN

// Zero-overhead weak-reference UIViewController leak tracker (main-thread only).
// Records non-system VCs observed in active windows; if a VC stays alive >= 3s after leaving the
// active hierarchy (window == nil && parent == nil && presenting == nil), reports it as a leak suspect.
@interface PGStubLeakTracker : NSObject
+ (NSArray<NSDictionary *> *)trackAndCollectFromWindows:(NSArray<UIWindow *> *)windows;
@end

NS_ASSUME_NONNULL_END
