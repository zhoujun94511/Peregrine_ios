// Deliberately tiny HOST boundary, not UIKit and not a hit-testing engine.
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <dispatch/dispatch.h>
#include <math.h>

NS_ASSUME_NONNULL_BEGIN
@protocol UICoordinateSpace <NSObject>
@end
@class UIWindow, UIEvent;

@interface UIScreen : NSObject
+ (UIScreen *)mainScreen;
@property (nonatomic, readonly) id<UICoordinateSpace> coordinateSpace;
@property (nonatomic) CGRect bounds;
@end

typedef uint64_t UIAccessibilityTraits;
enum { UIAccessibilityTraitButton = 1, UIAccessibilityTraitLink = 2, UIAccessibilityTraitNotEnabled = 4 };
@class UIColor, UIGestureRecognizer;

@interface UIView : NSObject
@property (nonatomic) CGRect bounds;
@property (nonatomic, getter=isHidden) BOOL hidden;
@property (nonatomic) CGFloat alpha;
@property (nonatomic) BOOL userInteractionEnabled;
@property (nonatomic) BOOL clipsToBounds;
@property (nonatomic, strong, nullable) UIColor *backgroundColor;
@property (nonatomic, copy, nullable) NSString *accessibilityIdentifier, *accessibilityValue, *accessibilityLabel;
@property (nonatomic) UIAccessibilityTraits accessibilityTraits;
@property (nonatomic, copy) NSArray<UIGestureRecognizer *> *gestureRecognizers;
@property (nonatomic, readonly) NSArray<UIView *> *subviews;
@property (nonatomic, weak, readonly, nullable) UIView *superview;
@property (nonatomic, readonly, nullable) UIWindow *window;
- (void)addSubview:(UIView *)view;
- (BOOL)isDescendantOfView:(UIView *)view;
- (CGRect)convertRect:(CGRect)rect toCoordinateSpace:(id<UICoordinateSpace>)space;
- (nullable id)nextResponder;
@end

@interface UIWindow : UIView <UICoordinateSpace>
@property (nonatomic, strong) UIScreen *screen;
@property (nonatomic) CGFloat windowLevel;
@property (nonatomic, getter=isKeyWindow) BOOL keyWindow;
- (CGPoint)convertPoint:(CGPoint)point fromCoordinateSpace:(id<UICoordinateSpace>)space;
- (nullable UIView *)hitTest:(CGPoint)point withEvent:(nullable UIEvent *)event;
@end

@interface UIColor : NSObject
- (BOOL)getRed:(CGFloat *)r green:(CGFloat *)g blue:(CGFloat *)b alpha:(CGFloat *)a;
@end
@interface UIControl : UIView
@property (nonatomic) BOOL enabled;
@end
@interface UITextField : UIControl
@property (nonatomic) BOOL secureTextEntry;
@end
@interface UITextView : UIView
@property (nonatomic) BOOL secureTextEntry;
@end
@interface UIScrollView : UIView
@property (nonatomic) BOOL scrollEnabled;
@end
@interface UITableViewCell : UIView @end
@interface UICollectionViewCell : UIView @end
@interface UIGestureRecognizer : NSObject
@property (nonatomic) BOOL enabled;
@end
@interface UITapGestureRecognizer : UIGestureRecognizer @end
enum { UIModalPresentationPageSheet = 1, UIModalPresentationFormSheet = 2 };
@interface UISheetPresentationController : NSObject @end
@interface UIViewController : NSObject
@property (nonatomic, strong) UIView *view;
@property (nonatomic, strong, nullable) UIViewController *presentingViewController;
@property (nonatomic) NSInteger modalPresentationStyle;
@property (nonatomic, strong, nullable) id presentationController;
@property (nonatomic, getter=isViewLoaded) BOOL viewLoaded;
@end
enum { UISceneActivationStateUnattached = -1 };
@interface UIScene : NSObject
@property (nonatomic) NSInteger activationState;
@end
@interface UIWindowScene : UIScene
@property (nonatomic, copy) NSArray<UIWindow *> *windows;
@end
FOUNDATION_EXPORT NSString *const UIApplicationDidFinishLaunchingNotification;
@interface UIApplication : NSObject
+ (instancetype)sharedApplication;
@property (nonatomic, copy) NSSet<UIScene *> *connectedScenes;
@property (nonatomic, copy) NSArray<UIWindow *> *windows;
@end
NS_ASSUME_NONNULL_END
