// Standalone portrait UIKit app. Link the real peregrine_stub framework and
// expose its stub.h; no replacement Stub, server, scene delegate or hitTest
// override is used. Launch without stubPort. The parent session owns builds,
// the two independent UIKit test launches, and saving facts after each test.
//
// Capture all of self.view through PGStub once, before adding either marker.
// hit.fixture.contract is base64(UTF-8 JSON) of that static source contract;
// hit.fixture.facts is base64 of the current Documents/hit-facts.json bytes.
// Each process starts from zero and synchronously overwrites the facts file
// atomically, initially and after every touch-began or activation observation.
// Admission expects primary + clipped_cover only: 2 touches, 2 activations.
// A separate ground-truth launch taps the two negative points: 2 touches,
// interceptor_count=1, trap_count=1, and all four target activations remain 0.
#import <UIKit/UIKit.h>
#import <dlfcn.h>
#import <objc/runtime.h>
#import "stub.h"
#import "hit_fixture_targets.h"

@interface PGStub (PGHitTestFixtureSource)
- (NSDictionary *)elementNodeForView:(UIView *)view
                              clip:(CGRect)clip
                interactionAllowed:(BOOL)interactionAllowed;
@end

static NSString * const PGHitFixtureProducer = @"PGStub.elementNodeForView:clip:interactionAllowed:";

static NSArray<NSNumber *> *PGHitFixtureRect(CGRect rect)
{
    return @[@(rect.origin.x), @(rect.origin.y), @(rect.size.width), @(rect.size.height)];
}

static NSData *PGHitFixtureJSON(NSDictionary *value)
{
    NSError *error = nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:value options:NSJSONWritingSortedKeys error:&error];
    if(data == nil)
        [NSException raise:@"HitFixtureEvidence" format:@"JSON serialization failed: %@", error];
    return data;
}

@class PGHitTestFixtureController;

@interface PGHitTestFixtureWindow : UIWindow
@property (nonatomic, weak) PGHitTestFixtureController *fixture;
@end

@interface PGHitTestFixtureController : UIViewController
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSArray<NSNumber *> *> *expectedRects;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSNumber *> *activations;
@property (nonatomic, strong) UILabel *contractMarker;
@property (nonatomic, strong) UILabel *factsMarker;
@property (nonatomic, copy) NSDictionary *contract;
@property (nonatomic, copy) NSDictionary *provider;
@property (nonatomic, assign) NSUInteger totalTouches;
@property (nonatomic, assign) NSUInteger interceptorCount;
@property (nonatomic, assign) NSUInteger trapCount;
- (void)noteTouchesBegan:(NSUInteger)count;
@end

@implementation PGHitTestFixtureWindow
- (void)sendEvent:(UIEvent *)event
{
    if(event.type == UIEventTypeTouches)
    {
        NSUInteger began = 0;
        for(UITouch *touch in [event touchesForWindow:self])
            if(touch.phase == UITouchPhaseBegan) began += 1;
        if(began > 0) [self.fixture noteTouchesBegan:began];
    }
    [super sendEvent:event];
}
@end

@implementation PGHitTestFixtureController
- (void)viewDidLoad
{
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.whiteColor;
    NSArray<NSDictionary *> *targets = PGHitFixtureTargets();
    self.expectedRects = [NSMutableDictionary dictionary];
    self.activations = [NSMutableDictionary dictionary];
    self.totalTouches = 0;
    self.interceptorCount = 0;
    self.trapCount = 0;

    UIControl *trap = [[UIControl alloc] initWithFrame:self.view.bounds];
    trap.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    trap.backgroundColor = [UIColor colorWithWhite:0.96 alpha:1];
    trap.accessibilityIdentifier = @"hit.trap";
    trap.isAccessibilityElement = NO;
    [trap addTarget:self action:@selector(trapActivated:) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:trap];

    [self addTarget:targets[0][@"identifier"] label:targets[0][@"label"] frame:CGRectMake(30, 200, 140, 44)
            parent:self.view expectedRect:CGRectMake(30, 200, 140, 44)];
    [self addTarget:targets[1][@"identifier"] label:targets[1][@"label"] frame:CGRectMake(210, 200, 140, 44)
            parent:self.view expectedRect:CGRectMake(210, 200, 140, 44)];

    // Clear color does not disable ordinary UIControl event interception.
    UIControl *interceptor = [[UIControl alloc] initWithFrame:CGRectMake(210, 200, 140, 44)];
    interceptor.accessibilityIdentifier = @"hit.interceptor";
    interceptor.accessibilityLabel = @"Transparent interceptor";
    interceptor.isAccessibilityElement = YES;
    interceptor.backgroundColor = UIColor.clearColor;
    interceptor.alpha = 1;
    interceptor.userInteractionEnabled = YES;
    [interceptor addTarget:self action:@selector(interceptorActivated:) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:interceptor];

    [self addTarget:targets[2][@"identifier"] label:targets[2][@"label"] frame:CGRectMake(30, 320, 140, 44)
            parent:self.view expectedRect:CGRectMake(30, 320, 140, 44)];
    // This later sibling's child has the target's full screen-space frame, but
    // its disjoint parent clips it away. Raw child bounds are not a real cover.
    UIView *clippedParent = [[UIView alloc] initWithFrame:CGRectMake(260, 330, 30, 30)];
    clippedParent.accessibilityIdentifier = @"hit.clipped_cover.parent";
    clippedParent.backgroundColor = UIColor.clearColor;
    clippedParent.clipsToBounds = YES;
    [self.view addSubview:clippedParent];
    UIView *inner = [[UIView alloc] initWithFrame:CGRectMake(-230, -10, 140, 44)];
    inner.accessibilityIdentifier = @"hit.clipped_cover.inner";
    inner.backgroundColor = UIColor.blackColor;
    [clippedParent addSubview:inner];

    // With clipsToBounds=NO the button is drawn, but default parent pointInside
    // rejects its center. The backmost trap receives that coordinate tap.
    UIView *outsideParent = [[UIView alloc] initWithFrame:CGRectMake(270, 450, 30, 30)];
    outsideParent.accessibilityIdentifier = @"hit.outside_parent.container";
    outsideParent.backgroundColor = UIColor.clearColor;
    outsideParent.clipsToBounds = NO;
    [self.view addSubview:outsideParent];
    [self addTarget:targets[3][@"identifier"] label:targets[3][@"label"] frame:CGRectMake(-240, 0, 140, 44)
            parent:outsideParent expectedRect:CGRectMake(30, 450, 140, 44)];
}

- (void)addTarget:(NSString *)identifier label:(NSString *)label frame:(CGRect)frame
           parent:(UIView *)parent expectedRect:(CGRect)expectedRect
{
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    button.frame = frame;
    button.backgroundColor = [UIColor colorWithRed:0.75 green:0.88 blue:1 alpha:1];
    button.accessibilityIdentifier = identifier;
    button.accessibilityLabel = label;
    button.isAccessibilityElement = YES;
    [button setTitle:label forState:UIControlStateNormal];
    [button addTarget:self action:@selector(targetActivated:) forControlEvents:UIControlEventTouchUpInside];
    [parent addSubview:button];
    self.expectedRects[identifier] = PGHitFixtureRect(expectedRect);
    self.activations[identifier] = @0;
}

- (UILabel *)addMarker:(NSString *)identifier label:(NSString *)label top:(CGFloat)top
{
    UILabel *marker = [[UILabel alloc] initWithFrame:CGRectMake(16, top, self.view.bounds.size.width - 32, 24)];
    marker.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    marker.isAccessibilityElement = YES;
    marker.accessibilityIdentifier = identifier;
    marker.accessibilityLabel = label;
    marker.text = @"";
    [self.view addSubview:marker];
    return marker;
}

- (void)viewDidAppear:(BOOL)animated
{
    [super viewDidAppear:animated];
    if(self.contract != nil) return;
    [self.view.window layoutIfNeeded];
    [self.view layoutIfNeeded];

    PGStub *stub = [PGStub new];
    // One real root call retains sibling order, the interceptor and the trap.
    // Freeze this tree; never recapture it after the marker views are added.
    NSDictionary *root = [stub elementNodeForView:self.view clip:UIScreen.mainScreen.bounds interactionAllowed:YES];
    if(root == nil)
        [NSException raise:@"HitFixtureEvidence" format:@"PGStub omitted the fixture root"];
    self.contract = @{
        @"version": @1,
        @"producer": PGHitFixtureProducer,
        @"source_tree": @[root],
        @"expected_reachable": @{
            @"hit.primary": @YES, @"hit.intercepted": @NO,
            @"hit.clipped_cover": @YES, @"hit.outside_parent": @NO
        },
        @"expected_rects": [self.expectedRects copy],
        @"ground_truth_points": @{
            @"intercepted": @[@280, @222],
            @"outside_parent": @[@100, @472]
        }
    };

    NSBundle *providerBundle = [NSBundle bundleForClass:stub.class];
    IMP implementation = class_getMethodImplementation(stub.class, @selector(elementNodeForView:clip:interactionAllowed:));
    Dl_info image = {0};
    if(implementation == NULL || dladdr((const void *)implementation, &image) == 0 || image.dli_fname == NULL)
        [NSException raise:@"HitFixtureEvidence" format:@"Cannot identify the loaded PGStub producer image"];
    NSString *imagePath = [NSString stringWithUTF8String:image.dli_fname];
    if(imagePath.length == 0)
        [NSException raise:@"HitFixtureEvidence" format:@"Loaded PGStub producer image path is invalid"];
    self.provider = @{
        @"class": NSStringFromClass(stub.class),
        @"selector": @"elementNodeForView:clip:interactionAllowed:",
        @"bundle_identifier": providerBundle.bundleIdentifier ?: @"",
        @"bundle_path": providerBundle.bundlePath ?: @"",
        @"framework_path": providerBundle.bundlePath ?: @"",
        @"image_path": imagePath,
        @"dyld_framework_path": NSProcessInfo.processInfo.environment[@"DYLD_FRAMEWORK_PATH"] ?: @"",
        @"dyld_library_path": NSProcessInfo.processInfo.environment[@"DYLD_LIBRARY_PATH"] ?: @""
    };

    self.contractMarker = [self addMarker:@"hit.fixture.contract" label:@"Hit test fixture contract" top:100];
    self.factsMarker = [self addMarker:@"hit.fixture.facts" label:@"Hit test fixture facts" top:130];
    [self writeFacts];
    self.contractMarker.accessibilityValue = [PGHitFixtureJSON(self.contract) base64EncodedStringWithOptions:0];
}

- (void)writeFacts
{
    if(self.contract == nil || self.provider == nil)
        [NSException raise:@"HitFixtureEvidence" format:@"Cannot record touches before capturing the production source contract"];
    NSDictionary *facts = @{
        @"version": @1,
        @"contract": self.contract,
        @"provider": self.provider,
        @"activations": [self.activations copy],
        @"total_touches": @(self.totalTouches),
        @"interceptor_count": @(self.interceptorCount),
        @"trap_count": @(self.trapCount)
    };
    NSData *data = PGHitFixtureJSON(facts);
    NSURL *directory = [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
    if(directory == nil)
        [NSException raise:@"HitFixtureEvidence" format:@"Documents directory is unavailable"];
    NSError *error = nil;
    if(![NSFileManager.defaultManager createDirectoryAtURL:directory withIntermediateDirectories:YES attributes:nil error:&error])
        [NSException raise:@"HitFixtureEvidence" format:@"Cannot create Documents directory: %@", error];
    NSURL *destination = [directory URLByAppendingPathComponent:@"hit-facts.json"];
    if(![data writeToURL:destination options:NSDataWritingAtomic error:&error])
        [NSException raise:@"HitFixtureEvidence" format:@"Cannot atomically persist hit-test facts: %@", error];
    // Publish exactly the successfully persisted bytes, including touch-began
    // observations before UIKit later dispatches any TouchUpInside activation.
    self.factsMarker.accessibilityValue = [data base64EncodedStringWithOptions:0];
}

- (void)noteTouchesBegan:(NSUInteger)count
{
    self.totalTouches += count;
    [self writeFacts];
}

- (void)targetActivated:(UIButton *)sender
{
    NSString *identifier = sender.accessibilityIdentifier;
    if(self.activations[identifier] == nil)
        [NSException raise:@"HitFixtureEvidence" format:@"Unknown activated target: %@", identifier];
    self.activations[identifier] = @([self.activations[identifier] unsignedIntegerValue] + 1);
    [self writeFacts];
}

- (void)interceptorActivated:(UIControl *)sender
{
    self.interceptorCount += 1;
    [self writeFacts];
}

- (void)trapActivated:(UIControl *)sender
{
    self.trapCount += 1;
    [self writeFacts];
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations { return UIInterfaceOrientationMaskPortrait; }
- (BOOL)shouldAutorotate { return NO; }
@end

@interface PGHitTestFixtureDelegate : UIResponder <UIApplicationDelegate>
@property (nonatomic, strong) PGHitTestFixtureWindow *window;
@end

@implementation PGHitTestFixtureDelegate
- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)options
{
    self.window = [[PGHitTestFixtureWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    PGHitTestFixtureController *fixture = [PGHitTestFixtureController new];
    self.window.fixture = fixture;
    self.window.rootViewController = fixture;
    [self.window makeKeyAndVisible];
    return YES;
}
@end

int main(int argc, char *argv[])
{
    @autoreleasepool
    {
        if([NSProcessInfo.processInfo.environment[@"stubPort"] integerValue] > 0)
            [NSException raise:@"HitFixtureConfiguration" format:@"Unset stubPort; this fixture calls production PGStub directly"];
        return UIApplicationMain(argc, argv, nil, NSStringFromClass(PGHitTestFixtureDelegate.class));
    }
}
