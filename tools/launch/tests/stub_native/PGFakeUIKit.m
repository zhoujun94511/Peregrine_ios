#import "PGFakeUIKit.h"
#import <dispatch/dispatch.h>

@interface PGHostSpace : NSObject <UICoordinateSpace>
@property (nonatomic) CGAffineTransform toHost;
@end
@implementation PGHostSpace
@end

@interface UIScreen ()
@property (nonatomic, strong, readwrite) id<UICoordinateSpace> coordinateSpace;
@end

UIScreen *PGHostMakeScreen(CGAffineTransform screenToHost)
{
    UIScreen *screen = [UIScreen new];
    PGHostSpace *space = [PGHostSpace new];
    space.toHost = screenToHost;
    screen.coordinateSpace = space;
    screen.bounds = CGRectMake(0, 0, 300, 500);
    return screen;
}

@implementation UIScreen
+ (UIScreen *)mainScreen
{
    static UIScreen *screen;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ screen = PGHostMakeScreen(CGAffineTransformIdentity); });
    return screen;
}
@end

@implementation UIView
{
    NSMutableArray<UIView *> *_children;
    __weak UIView *_superview;
}
- (instancetype)init
{
    if((self = [super init]))
    {
        _alpha = 1;
        _userInteractionEnabled = YES;
        _children = [NSMutableArray array];
    }
    return self;
}
- (UIView *)superview { return _superview; }
- (NSArray<UIView *> *)subviews { return [_children copy]; }
- (CGRect)convertRect:(CGRect)rect toCoordinateSpace:(id<UICoordinateSpace>)space
{
    (void)space;
    return rect; // Scripted screen rectangle for host tree construction only.
}
- (id)nextResponder { return nil; }
- (UIWindow *)window
{
    if([self isKindOfClass:UIWindow.class]) return (UIWindow *)self;
    return _superview.window;
}
- (void)addSubview:(UIView *)view
{
    if(view->_superview != nil)
        [view->_superview->_children removeObjectIdenticalTo:view];
    view->_superview = self;
    [_children addObject:view];
}
- (BOOL)isDescendantOfView:(UIView *)view
{
    // Only the UIKit ancestry boundary is modeled here, not helper policy.
    for(UIView *ancestor = self; ancestor != nil; ancestor = ancestor.superview)
        if(ancestor == view) return YES;
    return NO;
}
@end

@implementation UIColor
- (BOOL)getRed:(CGFloat *)r green:(CGFloat *)g blue:(CGFloat *)b alpha:(CGFloat *)a
{ *r = 0; *g = 0; *b = 0; *a = 0; return YES; }
@end
@implementation UIControl
- (instancetype)init { if((self = [super init])) _enabled = YES; return self; }
@end
@implementation UITextField @end
@implementation UITextView @end
@implementation UIScrollView @end
@implementation UITableViewCell @end
@implementation UICollectionViewCell @end
@implementation UIGestureRecognizer @end
@implementation UITapGestureRecognizer @end
@implementation UISheetPresentationController @end
@implementation UIViewController @end
@implementation UIScene @end
@implementation UIWindowScene @end
NSString *const UIApplicationDidFinishLaunchingNotification = @"PGHostDidFinishLaunching";
@implementation UIApplication
+ (instancetype)sharedApplication
{
    // No application launch or scene enumeration is needed by the fixtures.
    [NSException raise:@"UnexpectedHostApplicationAccess" format:@"Override applicationWindows in tree fixtures"];
    return nil;
}
@end

@implementation UIWindow
- (instancetype)init
{
    if((self = [super init])) _screen = UIScreen.mainScreen;
    return self;
}
- (CGPoint)convertPoint:(CGPoint)point fromCoordinateSpace:(id<UICoordinateSpace>)space
{
    (void)point; (void)space;
    [NSException raise:@"UnconfiguredHostBoundary" format:@"Use PGHostWindow transport"];
    return CGPointZero;
}
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event
{
    (void)point; (void)event;
    [NSException raise:@"UnconfiguredHostBoundary" format:@"Use PGHostWindow transport"];
    return nil;
}
@end

@implementation PGHostView
- (BOOL)isDescendantOfView:(UIView *)view
{
    self.descendantCalls++;
    if(self.throwsOnDescendant)
        [NSException raise:@"HostDescendantException" format:@"scripted ancestry failure"];
    return [super isDescendantOfView:view];
}
@end

@implementation PGHostWindow
- (instancetype)init
{
    if((self = [super init])) _windowToScreen = CGAffineTransformIdentity;
    return self;
}
- (CGPoint)convertPoint:(CGPoint)point fromCoordinateSpace:(id<UICoordinateSpace>)space
{
    self.conversionCalls++;
    self.lastSourceSpace = space;
    self.lastScreenPoint = point;
    if(self.throwsOnConversion)
        [NSException raise:@"HostConversionException" format:@"scripted conversion failure"];
    // Pure coordinate transport through fixture-supplied affine transforms.
    // No midpoint, bounds, budget, reachability or window-admission decisions.
    PGHostSpace *source = (PGHostSpace *)space;
    PGHostSpace *destination = (PGHostSpace *)self.screen.coordinateSpace;
    CGPoint host = CGPointApplyAffineTransform(point, source.toHost);
    CGPoint screen = CGPointApplyAffineTransform(host, CGAffineTransformInvert(destination.toHost));
    return CGPointApplyAffineTransform(screen, CGAffineTransformInvert(self.windowToScreen));
}
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event
{
    self.hitTestCalls++;
    self.lastLocalPoint = point;
    self.lastEventWasNil = event == nil;
    if(self.throwsOnHitTest)
        [NSException raise:@"HostHitTestException" format:@"scripted public hitTest failure"];
    return self.transportHit;
}
@end
