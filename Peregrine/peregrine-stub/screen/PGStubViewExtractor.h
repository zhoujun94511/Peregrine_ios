#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

// Read-only UIKit / SwiftUI semantic view extraction, sensitive redaction,
// keyboard window inspection, and view controller stack diagnostics for peregrine-stub.
@interface PGStubViewExtractor : NSObject

+ (NSString *)canonicalTypeForView:(UIView *)view;
+ (NSString *)canonicalTypeForClassName:(NSString *)className traits:(UIAccessibilityTraits)traits secure:(BOOL)secure;
+ (BOOL)isSensitiveTextInput:(UIView *)view;
+ (NSString *)extractLabelForView:(UIView *)view;
+ (NSString *)extractValueForView:(UIView *)view sensitive:(BOOL)sensitive;

+ (BOOL)isSystemAuxiliaryWindow:(UIWindow *)window;
+ (NSArray<UIWindow *> *)businessWindowsFromWindows:(NSArray<UIWindow *> *)windows;
+ (NSDictionary<NSString *, id> *)keyboardStateFromWindows:(NSArray<UIWindow *> *)windows
                                              screenBounds:(CGRect)screenBounds;

+ (NSArray<NSDictionary *> *)syntheticAccessibilityChildrenForView:(UIView *)view
                                                              clip:(CGRect)clip
                                                interactionAllowed:(BOOL)interactionAllowed
                                                          deadline:(CFAbsoluteTime)deadline
                                                      visitedNodes:(NSUInteger *)visitedNodes
                                                          maxNodes:(NSUInteger)maxNodes
                                                         truncated:(BOOL *)truncated;

// Opt-in (PEREGRINE_STUB_WEBVIEW_DOM=1) non-blocking WKWebView visible DOM extraction.
+ (NSArray<NSDictionary *> *)syntheticWebViewDOMChildrenForView:(UIView *)view
                                                    screenOrigin:(CGPoint)screenOrigin
                                                            clip:(CGRect)clip
                                              interactionAllowed:(BOOL)interactionAllowed
                                                    visitedNodes:(NSUInteger *)visitedNodes
                                                        maxNodes:(NSUInteger)maxNodes
                                                       truncated:(BOOL *)truncated;

+ (NSDictionary<NSString *, id> *)controllerStateFromWindows:(NSArray<UIWindow *> *)windows;

+ (NSSet<NSString *> *)configuredExcludedClasses;
+ (NSUInteger)configuredMaxNodesWithDefault:(NSUInteger)defaultMax ceiling:(NSUInteger)ceiling;

@end

NS_ASSUME_NONNULL_END
