// Standalone UIKit app. Never link this file into Peregrine or another app.
// Build/install only in the parent's single leased simulator verification phase.
// Example (from the repository root, Apple Silicon; no network required):
//   FIXTURE_APP="$TMPDIR/LiveBindingFixture.app"
//   mkdir -p "$FIXTURE_APP"
//   xcrun --sdk iphonesimulator clang -arch arm64 -fobjc-arc -fmodules \
//     -isysroot "$(xcrun --sdk iphonesimulator --show-sdk-path)" \
//     -mios-simulator-version-min=16.4 -framework UIKit -framework Foundation \
//     tools/launch/tests/fixtures/live_binding_fixture.m \
//     -o "$FIXTURE_APP/LiveBindingFixture"
// Supply Info.plist with CFBundleExecutable=LiveBindingFixture,
// CFBundleIdentifier=com.peregrine.LiveBindingFixture, CFBundlePackageType=APPL,
// CFBundleName=LiveBindingFixture, CFBundleVersion=1,
// CFBundleShortVersionString=1.0, MinimumOSVersion=16.4,
// UIDeviceFamily=[1,2], UILaunchScreen={}, UISupportedInterfaceOrientations=
// [UIInterfaceOrientationPortrait], and CFBundleURLTypes=[{CFBundleURLName=
// com.peregrine.LiveBindingFixture, CFBundleURLSchemes=[peregrine-binding-fixture]}].
// Do not supply UIApplicationSceneManifest: this app uses the app-delegate URL API.
// Ad-hoc sign the .app, then install it on the parent's leased device.
// Protocol: peregrine-binding-fixture://mode?mode=reset&source=normal&token=<UUID>
// reset sources: normal / underscore / longID. Subsequent modes preserve counters:
// normal / move / missing / label / reuse / disabled / duplicate / jitter /
// underscore / longID. Every accepted request increments revision and echoes token
// only AFTER the view mutation and layout have completed. No timer drives mutations.
#import <UIKit/UIKit.h>

#ifdef PG_ENABLED_STUB_FIXTURE
#import "stub.h"

@interface PGStub (PGLiveBindingEnabledContract)
- (NSMutableDictionary *)propertiesForView:(UIView *)view;
@end

static NSDictionary *PGLiveBindingStubContract(void)
{
    // Exercise the linked production producer on real UIKit objects. These
    // detached views test source properties only; they add no tappable targets.
    PGStub *stub = [PGStub new];
    UIControl *control = [[UIControl alloc] initWithFrame:CGRectMake(0, 0, 80, 30)];
    control.accessibilityIdentifier = @"control_true";
    control.enabled = YES;
    NSDictionary *controlTrue = [stub propertiesForView:control];
    control.accessibilityIdentifier = @"control_false";
    control.enabled = NO;
    NSDictionary *controlFalse = [stub propertiesForView:control];

    UIView *plain = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 80, 30)];
    plain.accessibilityIdentifier = @"view_unknown";
    UIView *traitDisabled = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 80, 30)];
    traitDisabled.accessibilityIdentifier = @"not_enabled_trait";
    traitDisabled.accessibilityTraits |= UIAccessibilityTraitNotEnabled;

    UIControl *disabledParent = [[UIControl alloc] initWithFrame:CGRectMake(0, 0, 100, 50)];
    disabledParent.enabled = NO;
    UIView *intermediate = [[UIView alloc] initWithFrame:disabledParent.bounds];
    [disabledParent addSubview:intermediate];
    UILabel *disabledChild = [[UILabel alloc] initWithFrame:CGRectMake(0, 0, 80, 30)];
    disabledChild.accessibilityIdentifier = @"disabled_control_label";
    [intermediate addSubview:disabledChild];

    UIButton *enabledParent = [UIButton buttonWithType:UIButtonTypeSystem];
    enabledParent.frame = CGRectMake(0, 0, 100, 50);
    enabledParent.enabled = YES;
    UILabel *unknownChild = [[UILabel alloc] initWithFrame:CGRectMake(0, 0, 80, 30)];
    unknownChild.accessibilityIdentifier = @"enabled_control_label";
    [enabledParent addSubview:unknownChild];

    return @{
        @"version": @1, @"producer": @"PGStub.propertiesForView:",
        @"cases": @{
            @"control_true": controlTrue, @"control_false": controlFalse,
            @"view_unknown": [stub propertiesForView:plain],
            @"not_enabled_trait": [stub propertiesForView:traitDisabled],
            @"disabled_control_label": [stub propertiesForView:disabledChild],
            @"enabled_control_label": [stub propertiesForView:unknownChild]
        },
        @"inputs": @{
            @"disabled_parent_enabled": @(disabledParent.enabled),
            @"disabled_label_has_not_enabled_trait": @((disabledChild.accessibilityTraits & UIAccessibilityTraitNotEnabled) != 0),
            @"enabled_parent_enabled": @(enabledParent.enabled),
            @"enabled_label_has_not_enabled_trait": @((unknownChild.accessibilityTraits & UIAccessibilityTraitNotEnabled) != 0),
            @"trait_view_is_control": @([traitDisabled isKindOfClass:UIControl.class]),
            @"trait_view_has_not_enabled_trait": @((traitDisabled.accessibilityTraits & UIAccessibilityTraitNotEnabled) != 0)
        }
    };
}
#endif

@class PGLiveBindingFixtureController;

@interface PGLiveBindingFixtureWindow : UIWindow
@property (nonatomic, weak) PGLiveBindingFixtureController *fixture;
@end

@interface PGLiveBindingFixtureController : UIViewController
@property (nonatomic, copy) NSString *instanceID;
@property (nonatomic, copy) NSString *source;
@property (nonatomic, copy) NSString *mode;
@property (nonatomic, copy) NSString *token;
@property (nonatomic, assign) NSUInteger revision;
@property (nonatomic, assign) NSUInteger taps;
@property (nonatomic, assign) NSUInteger activations;
@property (nonatomic, assign) NSUInteger trapTaps;
@property (nonatomic, assign) NSUInteger primaryGeneration;
@property (nonatomic, strong) UILabel *appliedMarker;
@property (nonatomic, strong) UILabel *revisionMarker;
@property (nonatomic, strong) UILabel *tapMarker;
@property (nonatomic, strong) UILabel *activationMarker;
@property (nonatomic, strong) UILabel *trapMarker;
@property (nonatomic, strong) UILabel *primaryGenerationMarker;
@property (nonatomic, strong) NSMutableArray<UIButton *> *buttons;
@property (nonatomic, strong) UIButton *primary;
@property (nonatomic, strong) UIButton *decoy;
@property (nonatomic, strong) NSMutableArray<UIView *> *markers;
- (BOOL)applyURL:(NSURL *)url;
- (void)noteTouchBegan;
@end

@implementation PGLiveBindingFixtureWindow
- (void)sendEvent:(UIEvent *)event
{
    // Count actual touch deliveries even if a disabled/missing target cannot
    // fire UIControl actions. A blind old-coordinate tap can never pass as zero.
    if(event.type == UIEventTypeTouches)
        for(UITouch *touch in event.allTouches)
            if(touch.phase == UITouchPhaseBegan) [self.fixture noteTouchBegan];
    [super sendEvent:event];
}
@end

@implementation PGLiveBindingFixtureController
- (UILabel *)marker:(NSString *)identifier text:(NSString *)text frame:(CGRect)frame
{
    UILabel *label = [[UILabel alloc] initWithFrame:frame];
    label.text = text;
    label.numberOfLines = 0;
    label.font = [UIFont systemFontOfSize:12];
    label.isAccessibilityElement = YES;
    label.accessibilityIdentifier = identifier;
    [self.view addSubview:label];
    [self.markers addObject:label];
    return label;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.whiteColor;
    self.instanceID = NSUUID.UUID.UUIDString;
    self.source = @"normal";
    self.mode = @"normal";
    self.token = @"launch";
    self.markers = [NSMutableArray array];
    self.buttons = [NSMutableArray array];
    CGFloat width = self.view.bounds.size.width - 32;
    CGFloat top = 60;
    [self marker:@"binding.fixture" text:@"PG live binding fixture v1" frame:CGRectMake(16, top, width, 24)];
    self.appliedMarker = [self marker:@"binding.applied" text:@"" frame:CGRectMake(16, top + 26, width, 64)];
    self.revisionMarker = [self marker:@"binding.revision" text:@"0" frame:CGRectMake(16, top + 92, width, 22)];
    [self marker:@"binding.instance" text:self.instanceID frame:CGRectMake(16, top + 116, width, 24)];
    self.tapMarker = [self marker:@"binding.taps" text:@"0" frame:CGRectMake(16, top + 144, 88, 24)];
    self.activationMarker = [self marker:@"binding.activations" text:@"0" frame:CGRectMake(112, top + 144, 88, 24)];
    self.trapMarker = [self marker:@"binding.trapTaps" text:@"0" frame:CGRectMake(208, top + 144, 88, 24)];
    self.primaryGenerationMarker = [self marker:@"binding.primaryGeneration" text:@"0" frame:CGRectMake(16, top + 172, width, 24)];
#ifdef PG_ENABLED_STUB_FIXTURE
    NSError *contractError = nil;
    NSData *contractData = [NSJSONSerialization dataWithJSONObject:PGLiveBindingStubContract() options:0 error:&contractError];
    NSString *contractJSON = contractData ? [[NSString alloc] initWithData:contractData encoding:NSUTF8StringEncoding] : contractError.localizedDescription;
    UILabel *contractMarker = [self marker:@"binding.stubContract" text:@"Stub enabled source contract" frame:CGRectMake(16, top + 200, width, 16)];
    contractMarker.accessibilityLabel = contractJSON ?: @"Stub contract serialization failed";
#endif
    [self rebuildButtons];
    [self publishMarkers];
}

- (NSString *)targetIdentifier
{
    if([self.source isEqual:@"underscore"]) return @"_primary_action";
    if([self.source isEqual:@"longID"])
        return [@"primary." stringByPaddingToLength:192 withString:@"abcdef0123456789." startingAtIndex:0];
    return @"primary";
}

- (UIButton *)button:(NSString *)identifier label:(NSString *)label frame:(CGRect)frame trap:(BOOL)trap
{
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    button.frame = frame;
    button.accessibilityIdentifier = identifier;
    button.accessibilityLabel = label;
    button.isAccessibilityElement = YES;
    [button setTitle:label forState:UIControlStateNormal];
    button.backgroundColor = [UIColor colorWithWhite:0.90 alpha:1];
    button.tag = trap ? 1 : 0;
    [button addTarget:self action:@selector(activated:) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:button];
    [self.buttons addObject:button];
    return button;
}

- (void)rebuildButtons
{
    // Retain the actual source UIButton for ordinary mutations. Only reuse
    // replaces that object; label changes the existing object's semantics.
    for(UIButton *button in [self.buttons copy])
        if(button != self.primary && button != self.decoy)
        {
            [button removeFromSuperview];
            [self.buttons removeObject:button];
        }
    if([self.mode isEqual:@"reset"] || [self.mode isEqual:@"reuse"] || [self.mode isEqual:@"missing"])
    {
        [self.primary removeFromSuperview];
        if(self.primary) [self.buttons removeObject:self.primary];
        self.primary = nil;
    }
    CGFloat width = MIN(240, self.view.bounds.size.width - 56);
    CGRect base = CGRectMake(28, 280, width, 64);
    // Deliberately first in accessibility order. A literal _primary_action must
    // not be parsed as query index zero and fall through to the old point.
    if(!self.decoy) self.decoy = [self button:@"binding.decoy" label:@"Other action" frame:CGRectOffset(base, 0, 78) trap:YES];
    CGRect current = base;
    if([self.mode isEqual:@"move"]) current = CGRectOffset(base, 0, 150);
    if([self.mode isEqual:@"jitter"]) current = CGRectOffset(base, 4, 3);
    BOOL missing = [self.mode isEqual:@"missing"];
    BOOL changedLabel = [self.mode isEqual:@"label"] || [self.mode isEqual:@"reuse"];
    if(!missing)
    {
        if(!self.primary)
        {
            self.primary = [self button:[self targetIdentifier] label:@"Open A" frame:current trap:NO];
            self.primaryGeneration += 1;
        }
        self.primary.frame = current;
        self.primary.accessibilityIdentifier = [self targetIdentifier];
        self.primary.accessibilityLabel = changedLabel ? @"Open B" : @"Open A";
        [self.primary setTitle:self.primary.accessibilityLabel forState:UIControlStateNormal];
        self.primary.enabled = ![self.mode isEqual:@"disabled"];
    }
    if([self.mode isEqual:@"move"] || missing)
        [self button:@"binding.oldPointTrap" label:@"Old location" frame:base trap:YES];
    if([self.mode isEqual:@"duplicate"])
        [self button:[self targetIdentifier] label:@"Open A" frame:CGRectOffset(base, 8, 4) trap:NO];
    // Partial overlap leaves both duplicate buttons exposed. Explicit ordering
    // prevents UIKit from combining the two into a single accessibility group.
    self.view.accessibilityElements = [self.markers arrayByAddingObjectsFromArray:self.buttons];
    [self.view setNeedsLayout];
    [self.view layoutIfNeeded];
}

- (void)publishMarkers
{
    self.appliedMarker.text = [NSString stringWithFormat:@"mode=%@;source=%@;token=%@", self.mode, self.source, self.token];
    self.revisionMarker.text = [NSString stringWithFormat:@"%lu", (unsigned long)self.revision];
    self.tapMarker.text = [NSString stringWithFormat:@"%lu", (unsigned long)self.taps];
    self.activationMarker.text = [NSString stringWithFormat:@"%lu", (unsigned long)self.activations];
    self.trapMarker.text = [NSString stringWithFormat:@"%lu", (unsigned long)self.trapTaps];
    self.primaryGenerationMarker.text = [NSString stringWithFormat:@"%lu", (unsigned long)self.primaryGeneration];
}

- (BOOL)applyURL:(NSURL *)url
{
    if(![url.scheme isEqual:@"peregrine-binding-fixture"] || ![url.host isEqual:@"mode"]) return NO;
    NSMutableDictionary<NSString *, NSString *> *query = [NSMutableDictionary dictionary];
    for(NSURLQueryItem *item in [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO].queryItems)
        if(item.value) query[item.name] = item.value;
    NSString *mode = query[@"mode"], *source = query[@"source"], *token = query[@"token"];
    if(![@[@"reset", @"normal", @"move", @"missing", @"label", @"reuse", @"disabled", @"duplicate", @"jitter", @"underscore", @"longID"] containsObject:mode] ||
       ![@[@"normal", @"underscore", @"longID"] containsObject:source] || token.length == 0) return NO;
    [self loadViewIfNeeded];
    if([mode isEqual:@"reset"])
    {
        self.taps = 0;
        self.activations = 0;
        self.trapTaps = 0;
        self.source = source;
    }
    else if(![source isEqual:self.source]) return NO;
    self.mode = mode;
    [self rebuildButtons];
    self.revision += 1;
    self.token = token;
    [self publishMarkers];
    return YES;
}

- (void)noteTouchBegan
{
    self.taps += 1;
    [self publishMarkers];
}

- (void)activated:(UIButton *)sender
{
    self.activations += 1;
    if(sender.tag == 1) self.trapTaps += 1;
    [self publishMarkers];
}
@end

@interface PGLiveBindingFixtureDelegate : UIResponder <UIApplicationDelegate>
@property (nonatomic, strong) PGLiveBindingFixtureWindow *window;
@end

@implementation PGLiveBindingFixtureDelegate
- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)options
{
    self.window = [[PGLiveBindingFixtureWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    PGLiveBindingFixtureController *fixture = [PGLiveBindingFixtureController new];
    self.window.fixture = fixture;
    self.window.rootViewController = fixture;
    [self.window makeKeyAndVisible];
    return YES;
}

- (BOOL)application:(UIApplication *)application openURL:(NSURL *)url options:(NSDictionary<UIApplicationOpenURLOptionsKey, id> *)options
{
    return [self.window.fixture applyURL:url];
}
@end

int main(int argc, char *argv[])
{
    @autoreleasepool { return UIApplicationMain(argc, argv, nil, NSStringFromClass(PGLiveBindingFixtureDelegate.class)); }
}
