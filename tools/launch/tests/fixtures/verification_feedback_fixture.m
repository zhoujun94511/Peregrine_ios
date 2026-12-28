// Standalone UIKit ground truth. No Stub, HTTP server, remote mutation, or test
// callback. Only real touches and UIKit target/action update these counters.
#import <UIKit/UIKit.h>

@class PGVerificationFeedbackController;
@interface PGVerificationFeedbackWindow : UIWindow
@property (nonatomic, weak) PGVerificationFeedbackController *fixture;
@end
@interface PGVerificationFeedbackController : UIViewController
@property (nonatomic) NSUInteger touches, opens, closes, others;
@property (nonatomic, copy) NSString *phase;
- (void)persist;
@end

@implementation PGVerificationFeedbackWindow
- (void)sendEvent:(UIEvent *)event
{
    if(event.type == UIEventTypeTouches)
        for(UITouch *touch in [event touchesForWindow:self])
            if(touch.phase == UITouchPhaseBegan) { self.fixture.touches++; [self.fixture persist]; }
    [super sendEvent:event];
}
@end

@implementation PGVerificationFeedbackController
- (void)viewDidLoad { [super viewDidLoad]; [self showHome]; }
- (void)persist
{
    NSDictionary *facts = @{@"phase": self.phase ?: @"initial", @"total_touches": @(self.touches),
        @"open_activations": @(self.opens), @"close_activations": @(self.closes), @"other_activations": @(self.others)};
    NSURL *directory = [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
    NSError *error = nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:facts options:NSJSONWritingSortedKeys error:&error];
    if(!data || ![data writeToURL:[directory URLByAppendingPathComponent:@"hit-facts.json"] options:NSDataWritingAtomic error:&error])
        NSLog(@"Verification fixture facts write failed: %@", error);
}
- (void)clearForPhase:(NSString *)phase
{
    for(UIView *view in self.view.subviews.copy) [view removeFromSuperview];
    self.phase = phase; self.view.backgroundColor = UIColor.whiteColor;
}
- (void)addText:(NSString *)text identifier:(NSString *)identifier frame:(CGRect)frame
{
    UILabel *label = [[UILabel alloc] initWithFrame:frame];
    label.text = text; label.numberOfLines = 0; label.isAccessibilityElement = YES;
    label.accessibilityIdentifier = identifier; [self.view addSubview:label];
}
- (void)addButton:(NSString *)title identifier:(NSString *)identifier frame:(CGRect)frame action:(SEL)action
{
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem]; button.frame = frame;
    [button setTitle:title forState:UIControlStateNormal]; button.accessibilityIdentifier = identifier;
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside]; [self.view addSubview:button];
}
- (void)showHome
{
    [self clearForPhase:@"home"]; CGFloat w = self.view.bounds.size.width;
    // A stable real NavigationBar supplies the ordinary activity through the
    // public snapshot producer, without overriding screen.activity in the test.
    UINavigationBar *bar = [[UINavigationBar alloc] initWithFrame:CGRectMake(0,60,w,44)];
    bar.accessibilityIdentifier = @"verification.home";
    [bar setItems:@[[[UINavigationItem alloc] initWithTitle:@"Home"]]]; [self.view addSubview:bar];
    [self addText:@"Independent home heading" identifier:@"verification.heading" frame:CGRectMake(24,125,w-48,32)];
    [self addText:@"Choose either destination." identifier:@"verification.description" frame:CGRectMake(24,165,w-48,36)];
    [self addButton:@"Open preview" identifier:@"verification.open" frame:CGRectMake(24,230,w-48,60) action:@selector(openPreview)];
    [self addButton:@"Other destination" identifier:@"verification.other" frame:CGRectMake(24,330,w-48,60) action:@selector(openOther)];
    [self persist];
}
- (void)openPreview
{
    self.opens++; [self clearForPhase:@"preview"];
    CGFloat w = self.view.bounds.size.width, h = self.view.bounds.size.height;
    UIImageView *image = [[UIImageView alloc] initWithFrame:CGRectMake(0.06*w,0.06*h,0.88*w,0.88*h)];
    image.image = [UIImage systemImageNamed:@"leaf.fill"]; image.isAccessibilityElement = YES;
    image.accessibilityLabel = @"Photo viewer"; image.userInteractionEnabled = YES; [self.view addSubview:image];
    [self addButton:@"Close" identifier:@"verification.close" frame:CGRectMake(12,65,60,44) action:@selector(closePreview)];
    [self persist];
}
- (void)closePreview { self.closes++; [self showHome]; }
- (void)openOther
{
    self.others++; [self clearForPhase:@"other"];
    [self addText:@"Other destination reached" identifier:@"verification.other.content" frame:CGRectMake(24,180,300,60)];
    [self persist];
}
@end

@interface PGVerificationFeedbackDelegate : UIResponder <UIApplicationDelegate>
@property (nonatomic, strong) PGVerificationFeedbackWindow *window;
@end
@implementation PGVerificationFeedbackDelegate
- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)options
{
    self.window = [[PGVerificationFeedbackWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    PGVerificationFeedbackController *controller = [PGVerificationFeedbackController new];
    self.window.fixture = controller; self.window.rootViewController = controller;
    [self.window makeKeyAndVisible]; return YES;
}
@end
int main(int argc, char *argv[])
{ @autoreleasepool { return UIApplicationMain(argc,argv,nil,NSStringFromClass(PGVerificationFeedbackDelegate.class)); } }
