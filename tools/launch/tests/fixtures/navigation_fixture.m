// Local simulator verification target, not linked into the explorer or Bird.
// Exercises real public XCUI navigation structure and delayed body readiness.
#import <UIKit/UIKit.h>

@interface PGNavigationFixture : UIViewController
@end
@implementation PGNavigationFixture
- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = @"Observation Fixture";
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    self.view.tintColor = UIColor.systemBlueColor;
    // A root navigation controller cannot pop on edge-back. This intentionally
    // lets verification distinguish one attempted BACK from repeated attempts.
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"Dismiss"
        style:UIBarButtonItemStylePlain target:self action:@selector(headerTapped)];
    UILabel *loading = [UILabel new];
    loading.text = @"Preparing content";
    loading.frame = CGRectMake(40, 280, 300, 40);
    loading.accessibilityIdentifier = @"fixture.loading";
    [self.view addSubview:loading];
    // Configured exclusion must remove this floating control from both action
    // candidates and readiness evidence. No explorer-specific target branch.
    UIButton *ignored = [UIButton buttonWithType:UIButtonTypeSystem];
    [ignored setTitle:@"Floating tool" forState:UIControlStateNormal];
    [ignored setTitleColor:UIColor.systemBlueColor forState:UIControlStateNormal];
    ignored.accessibilityIdentifier = @"fixture.ignored";
    ignored.frame = CGRectMake(240, 600, 150, 44);
    [ignored addTarget:self action:@selector(headerTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:ignored];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 9 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        [loading removeFromSuperview];
        UIButton *body = [UIButton buttonWithType:UIButtonTypeSystem];
        [body setTitle:@"Continue" forState:UIControlStateNormal];
        [body setTitleColor:UIColor.systemBlueColor forState:UIControlStateNormal];
        body.accessibilityIdentifier = @"fixture.body";
        body.frame = CGRectMake(40, 280, 300, 60);
        [body addTarget:self action:@selector(bodyTapped:) forControlEvents:UIControlEventTouchUpInside];
        [self.view addSubview:body];
    });
}
- (void)headerTapped
{
    self.title = @"Unexpected header tap";
}
- (void)bodyTapped:(UIButton *)button
{
    [button setTitle:@"Body confirmed" forState:UIControlStateNormal];
    button.accessibilityIdentifier = @"fixture.confirmed";
}
@end

@interface PGFixtureDelegate : UIResponder <UIApplicationDelegate>
@property (nonatomic, strong) UIWindow *window;
@end
@implementation PGFixtureDelegate
- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)options
{
    self.window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    self.window.rootViewController = [[UINavigationController alloc] initWithRootViewController:[PGNavigationFixture new]];
    [self.window makeKeyAndVisible];
    return YES;
}
@end

int main(int argc, char *argv[])
{
    @autoreleasepool { return UIApplicationMain(argc, argv, nil, NSStringFromClass(PGFixtureDelegate.class)); }
}
