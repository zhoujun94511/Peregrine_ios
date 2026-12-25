#import <UIKit/UIKit.h>

// Standalone UIKit evidence producer: no Stub, RPC or explorer commands.
@class PGInputFixtureController;
@interface PGInputFixtureTextView : UITextView
@property (nonatomic, weak) PGInputFixtureController *fixture;
@property (nonatomic) BOOL scheduled;
@property (nonatomic) BOOL releaseFocus;
@end
@interface PGInputFixtureController : UIViewController <UITextViewDelegate>
@property (nonatomic, copy) NSString *mode;
@property (nonatomic, strong) PGInputFixtureTextView *field;
@property (nonatomic) NSUInteger fieldTouches;
@property (nonatomic) NSUInteger focusRequests;
@property (nonatomic) BOOL becameFirstResponder;
@property (nonatomic) NSTimeInterval firstFocusAt;
@property (nonatomic) NSTimeInterval releasedFocusAt;
- (void)persist;
@end
@implementation PGInputFixtureTextView
- (BOOL)becomeFirstResponder
{
    self.fixture.focusRequests++;
    if(self.fixture.firstFocusAt == 0) self.fixture.firstFocusAt = NSProcessInfo.processInfo.systemUptime;
    if([self.fixture.mode isEqual:@"readonly"]) { [self.fixture persist]; return NO; }
    if(self.releaseFocus)
    {
        BOOL result = [super becomeFirstResponder];
        self.fixture.becameFirstResponder = result;
        if(result) self.fixture.releasedFocusAt = NSProcessInfo.processInfo.systemUptime;
        [self.fixture persist];
        return result;
    }
    if(!self.scheduled)
    {
        self.scheduled = YES;
        __weak PGInputFixtureTextView *weak = self;
        NSTimeInterval delay = [self.fixture.mode isEqual:@"changed"] ? 0.15 :
            ([self.fixture.mode isEqual:@"numeric"] ? 0.60 : 0.85);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            PGInputFixtureTextView *field = weak;
            if([field.fixture.mode isEqual:@"changed"])
            {
                UILabel *cover = [[UILabel alloc] initWithFrame:CGRectMake(20, 160, 350, 55)];
                cover.text = @"Close Advertisement";
                cover.accessibilityIdentifier = @"input.new.cover";
                [field.fixture.view addSubview:cover];
            }
            else { field.releaseFocus = YES; [field becomeFirstResponder]; }
            [field.fixture persist];
        });
    }
    [self.fixture persist];
    return NO;
}
@end
@interface PGInputFixtureWindow : UIWindow
@property (nonatomic, weak) PGInputFixtureController *fixture;
@end
@implementation PGInputFixtureWindow
- (void)sendEvent:(UIEvent *)event
{
    for(UITouch *touch in event.allTouches)
        if(touch.phase == UITouchPhaseEnded && [touch.view isDescendantOfView:self.fixture.field])
            self.fixture.fieldTouches++;
    [super sendEvent:event];
    [self.fixture persist];
}
@end
@implementation PGInputFixtureController
- (void)viewDidLoad
{
    [super viewDidLoad];
    self.mode = NSProcessInfo.processInfo.environment[@"INPUT_FIXTURE_MODE"] ?: @"delayed";
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    UILabel *label = [[UILabel alloc] initWithFrame:CGRectMake(24, 100, 340, 50)];
    label.text = @"Local input observation"; label.accessibilityIdentifier = @"input.heading";
    [self.view addSubview:label];
    self.field = [[PGInputFixtureTextView alloc] initWithFrame:CGRectMake(29, 270, 344, 122)];
    self.field.fixture = self; self.field.delegate = self;
    self.field.accessibilityIdentifier = @"input.field";
    self.field.backgroundColor = UIColor.secondarySystemBackgroundColor;
    self.field.font = [UIFont systemFontOfSize:20];
    self.field.autocorrectionType = UITextAutocorrectionTypeNo;
    self.field.spellCheckingType = UITextSpellCheckingTypeNo;
    if([self.mode isEqual:@"numeric"]) self.field.keyboardType = UIKeyboardTypeNumberPad;
    self.field.editable = ![self.mode isEqual:@"readonly"];
    [self.view addSubview:self.field];
    [self persist];
}
- (void)textViewDidChange:(UITextView *)textView { [self persist]; }
- (void)persist
{
    NSString *documents = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    NSDictionary *facts = @{@"mode": self.mode ?: @"", @"field_touches": @(self.fieldTouches),
        @"focus_requests": @(self.focusRequests), @"became_first_responder": @(self.becameFirstResponder),
        @"first_focus_uptime": @(self.firstFocusAt), @"released_focus_uptime": @(self.releasedFocusAt),
        @"text": self.field.text ?: @""};
    NSData *data = [NSJSONSerialization dataWithJSONObject:facts options:0 error:NULL];
    [data writeToFile:[documents stringByAppendingPathComponent:[NSString stringWithFormat:@"input-%@.json", self.mode]] atomically:YES];
    [data writeToFile:[documents stringByAppendingPathComponent:@"hit-facts.json"] atomically:YES];
}
@end
@interface PGInputFixtureDelegate : UIResponder <UIApplicationDelegate>
@property (nonatomic, strong) PGInputFixtureWindow *window;
@end
@implementation PGInputFixtureDelegate
- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)options
{
    self.window = [[PGInputFixtureWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    PGInputFixtureController *controller = [PGInputFixtureController new];
    self.window.fixture = controller; self.window.rootViewController = controller;
    [self.window makeKeyAndVisible]; return YES;
}
@end
int main(int argc, char *argv[])
{ @autoreleasepool { return UIApplicationMain(argc, argv, nil, NSStringFromClass(PGInputFixtureDelegate.class)); } }
