#import <Foundation/Foundation.h>
#if TARGET_OS_IPHONE
#import <UIKit/UIKit.h>
#else
#import "PGFakeUIKit.h"
#endif

NS_ASSUME_NONNULL_BEGIN

// Builds the serialized UI element tree and view-fact queries on the main thread
// under a bounded wall-clock and node/depth budget.
@interface PGStubTreeBuilder : NSObject

+ (NSArray<UIWindow *> *)applicationWindows;
+ (NSArray<UIWindow *> *)sortedWindowsFromWindows:(NSArray<UIWindow *> *)windows;
+ (NSArray<UIWindow *> *)contentWindowsFromWindows:(NSArray<UIWindow *> *)windows;
+ (CGRect)screenRectOfView:(UIView *)view;
+ (NSDictionary *)rectDictionary:(CGRect)rect;
+ (BOOL)uiViewScrollable:(UIView *)view;
+ (BOOL)uiViewClickable:(UIView *)view;
+ (NSString *)nonullNSString:(nullable NSString *)str;

@property (nonatomic, copy, nullable) BOOL (^shouldExposeViewBlock)(UIView *view);

- (BOOL)shouldExposeView:(UIView *)view;
- (NSArray *)buildElementTreeFromWindows:(NSArray<UIWindow *> *)allWindows stats:(NSDictionary<NSString *, id> * _Nullable * _Nullable)outStats;
- (nullable NSDictionary *)elementNodeForView:(UIView *)view windows:(NSArray<UIWindow *> *)allWindows clip:(CGRect)clip interactionAllowed:(BOOL)interactionAllowed;

@end

NS_ASSUME_NONNULL_END
