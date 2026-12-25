// Generic real-UIKit process-return fixture. No target-app code or remote service.
#import <UIKit/UIKit.h>

@interface PGExternalFixtureController : UIViewController
@property (nonatomic, strong) UIButton *entry;
@property (nonatomic, strong) UIButton *ordinary;
@property (nonatomic, assign) BOOL scheduled;
- (void)persist:(NSString *)event;
@end
@implementation PGExternalFixtureController
- (void)persist:(NSString *)event
{
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSMutableDictionary *facts = [[defaults dictionaryForKey:@"external.fixture.facts"] mutableCopy] ?: [NSMutableDictionary dictionary];
    facts[event] = @([facts[event] unsignedIntegerValue] + 1);
    facts[@"last_event"] = event;
    facts[@"last_uptime"] = @(NSProcessInfo.processInfo.systemUptime);
    [defaults setObject:facts forKey:@"external.fixture.facts"];
    [defaults synchronize];
    // The host must not infer delivery from cfprefsd's asynchronous disk cache.
    // Publish an independent, atomic fact file before returning from the event.
    NSString *directory = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    [[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:NULL];
    NSData *data = [NSJSONSerialization dataWithJSONObject:facts options:0 error:NULL];
    if(![data writeToFile:[directory stringByAppendingPathComponent:@"external-facts.json"] options:NSDataWritingAtomic error:NULL])
        [NSException raise:@"FixtureEvidenceWrite" format:@"Cannot persist external event facts"];
}
- (void)viewDidLoad
{
    [super viewDidLoad]; self.view.backgroundColor = UIColor.whiteColor;
    [self persist:@"launch"];
    self.entry = [UIButton buttonWithType:UIButtonTypeSystem];
    self.entry.frame = CGRectMake(40, 210, 300, 66);
    self.entry.accessibilityIdentifier = @"fixture.external.entry";
    [self.entry setTitle:@"Open application settings" forState:UIControlStateNormal];
    [self.entry addTarget:self action:@selector(openSettings) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:self.entry];
    self.ordinary = [UIButton buttonWithType:UIButtonTypeSystem];
    self.ordinary.frame = CGRectMake(40, 350, 300, 66);
    self.ordinary.accessibilityIdentifier = @"fixture.ordinary.entry";
    [self.ordinary setTitle:@"Other destination" forState:UIControlStateNormal];
    [self.ordinary addTarget:self action:@selector(ordinaryAction) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:self.ordinary];
    // Keep counters outside UI: source identity/values genuinely remain unchanged
    // across a Settings visit. These counters are evidence, never model input.
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center addObserver:self selector:@selector(becameActive) name:UIApplicationDidBecomeActiveNotification object:nil];
    [center addObserver:self selector:@selector(leftActive) name:UIApplicationWillResignActiveNotification object:nil];
}
- (void)openSettings
{
    [self persist:@"external_entry_activated"];
    if(self.scheduled) return;
    self.scheduled = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.9 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        self.scheduled = NO;
        [self persist:@"settings_requested"];
        [UIApplication.sharedApplication openURL:[NSURL URLWithString:UIApplicationOpenSettingsURLString] options:@{}
            completionHandler:^(BOOL success) { [self persist:success ? @"settings_opened" : @"settings_failed"]; }];
    });
}
- (void)ordinaryAction { [self persist:@"ordinary_entry_activated"]; }
- (void)becameActive { [self persist:@"became_active"]; }
- (void)leftActive { [self persist:@"left_active"]; }
- (void)dealloc { [NSNotificationCenter.defaultCenter removeObserver:self]; }
@end
@interface PGExternalFixtureDelegate : UIResponder <UIApplicationDelegate>
@property (nonatomic, strong) UIWindow *window;
@end
@implementation PGExternalFixtureDelegate
- (BOOL)application:(UIApplication *)app didFinishLaunchingWithOptions:(NSDictionary *)options
{
    self.window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    self.window.rootViewController = [PGExternalFixtureController new];
    [self.window makeKeyAndVisible]; return YES;
}
@end
int main(int argc, char *argv[])
{
    @autoreleasepool { return UIApplicationMain(argc, argv, nil, NSStringFromClass(PGExternalFixtureDelegate.class)); }
}
