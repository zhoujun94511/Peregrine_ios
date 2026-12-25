#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN
// An abstract host plane lets different screens have distinct coordinate spaces.
FOUNDATION_EXPORT UIScreen *PGHostMakeScreen(CGAffineTransform screenToHost);

@interface PGHostView : UIView
@property (nonatomic) BOOL throwsOnDescendant;
@property (nonatomic) NSUInteger descendantCalls;
@end

// Supplies a fixed public hitTest result; it never chooses a hit from geometry.
@interface PGHostWindow : UIWindow
@property (nonatomic) CGAffineTransform windowToScreen;
@property (nonatomic, weak, nullable) UIView *transportHit;
@property (nonatomic) BOOL throwsOnConversion;
@property (nonatomic) BOOL throwsOnHitTest;
@property (nonatomic) NSUInteger conversionCalls;
@property (nonatomic) NSUInteger hitTestCalls;
@property (nonatomic, strong, nullable) id<UICoordinateSpace> lastSourceSpace;
@property (nonatomic) CGPoint lastScreenPoint;
@property (nonatomic) CGPoint lastLocalPoint;
@property (nonatomic) BOOL lastEventWasNil;
@end
NS_ASSUME_NONNULL_END
