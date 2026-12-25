// Standalone UIKit app. Link the production peregrine_stub framework and make
// stub.h available to this translation unit; do not compile a replacement Stub.
// Supply a portrait app-delegate Info.plist without UIApplicationSceneManifest.
// No URL protocol or listener is used. Launch without the stubPort environment
// variable. The parent session owns all building, installation and Runner tests.
//
// Marker geometry.fixture.contract contains base64(UTF-8 JSON) with exactly:
// version, producer, source_tree, expected_rects, raw_frames. All rectangle
// arrays are [x,y,width,height] in screen points; raw_frames are FULL button
// frames, not their parent-relative UIView.frame values or clipped rectangles.
// Documents/geometry-facts.json retains that contract plus provider information,
// activations (per target ID), total_touches (touches beginning in this window),
// and trap_count (background UIControl activations). Every write is synchronous
// and atomic; evidence failures raise instead of silently losing a gesture.
#import <UIKit/UIKit.h>
#import "stub.h"

@interface PGStub (PGClippedGeometryFixtureSource)
- (NSDictionary *)elementNodeForView:(UIView *)view
                              clip:(CGRect)clip
                interactionAllowed:(BOOL)interactionAllowed;
@end

static NSString * const PGGeometryFixtureProducer = @"PGStub.elementNodeForView:clip:interactionAllowed:";

static NSArray<NSNumber *> *PGGeometryFixtureRect(CGRect rect)
{
    return @[@(rect.origin.x), @(rect.origin.y), @(rect.size.width), @(rect.size.height)];
}

static NSData *PGGeometryFixtureJSON(NSDictionary *value)
{
    NSError *error = nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:value options:NSJSONWritingSortedKeys error:&error];
    if(data == nil)
        [NSException raise:@"GeometryFixtureEvidence" format:@"JSON serialization failed: %@", error];
    return data;
}

@class PGClippedGeometryFixtureController;

@interface PGClippedGeometryFixtureWindow : UIWindow
@property (nonatomic, weak) PGClippedGeometryFixtureController *fixture;
@end

@interface PGClippedGeometryFixtureController : UIViewController
@property (nonatomic, strong) NSMutableArray<UIView *> *parents;
@property (nonatomic, strong) NSMutableArray<UIButton *> *targets;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSArray<NSNumber *> *> *expectedRects;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSNumber *> *activations;
@property (nonatomic, strong) UIControl *trap;
@property (nonatomic, strong) UILabel *contractMarker;
@property (nonatomic, copy) NSDictionary *contract;
@property (nonatomic, copy) NSDictionary *provider;
@property (nonatomic, assign) NSUInteger totalTouches;
@property (nonatomic, assign) NSUInteger trapCount;
- (void)noteTouchesBegan:(NSUInteger)count;
@end

@implementation PGClippedGeometryFixtureWindow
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

@implementation PGClippedGeometryFixtureController
- (void)viewDidLoad
{
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.whiteColor;
    self.parents = [NSMutableArray array];
    self.targets = [NSMutableArray array];
    self.expectedRects = [NSMutableDictionary dictionary];
    self.activations = [NSMutableDictionary dictionary];

    // Backmost, full-screen ordinary control: each original button center lies
    // outside its clipping parent and therefore lands here with default UIKit
    // hit testing. No hitTest override or gesture recognizer changes routing.
    self.trap = [[UIControl alloc] initWithFrame:self.view.bounds];
    self.trap.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.trap.backgroundColor = [UIColor colorWithWhite:0.96 alpha:1];
    self.trap.isAccessibilityElement = NO;
    [self.trap addTarget:self action:@selector(trapActivated:) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:self.trap];

    [self addTarget:@"geometry.left" label:@"Left clipped target"
       parentFrame:CGRectMake(60.25, 200.25, 60.5, 50.5) buttonFrame:CGRectMake(-80.25, 4.75, 140, 40)
      expectedRect:CGRectMake(60, 205, 60, 40)];
    [self addTarget:@"geometry.right" label:@"Right clipped target"
       parentFrame:CGRectMake(220, 300, 60, 50) buttonFrame:CGRectMake(0, 5, 140, 40)
      expectedRect:CGRectMake(220, 305, 60, 40)];
    [self addTarget:@"geometry.top" label:@"Top clipped target"
       parentFrame:CGRectMake(80, 430, 120, 40) buttonFrame:CGRectMake(10, -80, 100, 120)
      expectedRect:CGRectMake(90, 430, 100, 40)];
    [self addTarget:@"geometry.bottom" label:@"Bottom clipped target"
       parentFrame:CGRectMake(220, 560, 120, 40) buttonFrame:CGRectMake(10, 0, 100, 120)
      expectedRect:CGRectMake(230, 560, 100, 40)];

    // This marker is a sibling of all four parents. Only the parents are passed
    // to the production producer, so neither this marker nor the trap can enter
    // source_tree. Keep UIKit's real accessibility hierarchy and button frames.
    self.contractMarker = [[UILabel alloc] initWithFrame:CGRectMake(16, 100, self.view.bounds.size.width - 32, 24)];
    self.contractMarker.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    self.contractMarker.isAccessibilityElement = YES;
    self.contractMarker.accessibilityIdentifier = @"geometry.fixture.contract";
    self.contractMarker.accessibilityLabel = @"Clipped geometry fixture contract";
    self.contractMarker.text = @"";
    [self.view addSubview:self.contractMarker];
}

- (void)addTarget:(NSString *)identifier label:(NSString *)label
      parentFrame:(CGRect)parentFrame buttonFrame:(CGRect)buttonFrame expectedRect:(CGRect)expectedRect
{
    UIView *parent = [[UIView alloc] initWithFrame:parentFrame];
    parent.clipsToBounds = YES;
    parent.backgroundColor = [UIColor colorWithWhite:0.82 alpha:1];
    parent.isAccessibilityElement = NO;
    [self.view addSubview:parent];

    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    button.frame = buttonFrame;
    button.backgroundColor = [UIColor colorWithRed:0.75 green:0.88 blue:1 alpha:1];
    button.accessibilityIdentifier = identifier;
    button.accessibilityLabel = label;
    button.isAccessibilityElement = YES;
    [button setTitle:label forState:UIControlStateNormal];
    [button addTarget:self action:@selector(targetActivated:) forControlEvents:UIControlEventTouchUpInside];
    [parent addSubview:button];

    [self.parents addObject:parent];
    [self.targets addObject:button];
    self.expectedRects[identifier] = PGGeometryFixtureRect(expectedRect);
    self.activations[identifier] = @0;
}

- (void)viewDidAppear:(BOOL)animated
{
    [super viewDidAppear:animated];
    if(self.contract != nil) return;
    [self.view.window layoutIfNeeded];
    [self.view layoutIfNeeded];

    PGStub *stub = [PGStub new];
    NSMutableArray<NSDictionary *> *sourceTree = [NSMutableArray array];
    NSMutableDictionary<NSString *, NSArray<NSNumber *> *> *rawFrames = [NSMutableDictionary dictionary];
    CGRect screen = UIScreen.mainScreen.bounds;
    for(NSUInteger index = 0; index < self.parents.count; index++)
    {
        // Real attached UIKit parents, one production call per parent. Do not
        // synthesize elem_info or the new geometry.frame / geometry.clip fields.
        NSDictionary *node = [stub elementNodeForView:self.parents[index] clip:screen interactionAllowed:YES];
        if(node == nil)
            [NSException raise:@"GeometryFixtureEvidence" format:@"PGStub omitted parent for %@", self.targets[index].accessibilityIdentifier];
        [sourceTree addObject:node];
        UIButton *button = self.targets[index];
        rawFrames[button.accessibilityIdentifier] = PGGeometryFixtureRect(
            [button convertRect:button.bounds toCoordinateSpace:UIScreen.mainScreen.coordinateSpace]);
    }
    self.contract = @{
        @"version": @1,
        @"producer": PGGeometryFixtureProducer,
        @"source_tree": [sourceTree copy],
        @"expected_rects": [self.expectedRects copy],
        @"raw_frames": [rawFrames copy]
    };
    NSBundle *providerBundle = [NSBundle bundleForClass:stub.class];
    self.provider = @{
        @"class": NSStringFromClass(stub.class),
        @"selector": @"elementNodeForView:clip:interactionAllowed:",
        @"bundle_identifier": providerBundle.bundleIdentifier ?: @"",
        @"bundle_path": providerBundle.bundlePath ?: @"",
        @"dyld_framework_path": NSProcessInfo.processInfo.environment[@"DYLD_FRAMEWORK_PATH"] ?: @"",
        @"dyld_library_path": NSProcessInfo.processInfo.environment[@"DYLD_LIBRARY_PATH"] ?: @""
    };
    self.contractMarker.accessibilityValue = [PGGeometryFixtureJSON(self.contract) base64EncodedStringWithOptions:0];
    [self writeFacts];
}

- (void)writeFacts
{
    if(self.contract == nil || self.provider == nil)
        [NSException raise:@"GeometryFixtureEvidence" format:@"Cannot record touches before the production source contract is captured"];
    NSDictionary *facts = @{
        @"contract": self.contract,
        @"provider": self.provider,
        @"activations": [self.activations copy],
        @"total_touches": @(self.totalTouches),
        @"trap_count": @(self.trapCount)
    };
    NSURL *directory = [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
    if(directory == nil)
        [NSException raise:@"GeometryFixtureEvidence" format:@"Documents directory is unavailable"];
    NSError *error = nil;
    if(![NSFileManager.defaultManager createDirectoryAtURL:directory withIntermediateDirectories:YES attributes:nil error:&error])
        [NSException raise:@"GeometryFixtureEvidence" format:@"Cannot create Documents directory: %@", error];
    NSURL *destination = [directory URLByAppendingPathComponent:@"geometry-facts.json"];
    if(![PGGeometryFixtureJSON(facts) writeToURL:destination options:NSDataWritingAtomic error:&error])
        [NSException raise:@"GeometryFixtureEvidence" format:@"Cannot atomically persist geometry facts: %@", error];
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
        [NSException raise:@"GeometryFixtureEvidence" format:@"Unknown activated target: %@", identifier];
    self.activations[identifier] = @([self.activations[identifier] unsignedIntegerValue] + 1);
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

@interface PGClippedGeometryFixtureDelegate : UIResponder <UIApplicationDelegate>
@property (nonatomic, strong) PGClippedGeometryFixtureWindow *window;
@end

@implementation PGClippedGeometryFixtureDelegate
- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)options
{
    self.window = [[PGClippedGeometryFixtureWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    PGClippedGeometryFixtureController *fixture = [PGClippedGeometryFixtureController new];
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
        // PGStub's production +load observes launch. Fail before UIApplication
        // launches if an inherited port would activate its optional listener.
        if([NSProcessInfo.processInfo.environment[@"stubPort"] integerValue] > 0)
            [NSException raise:@"GeometryFixtureConfiguration" format:@"Unset stubPort; this fixture calls production PGStub directly"];
        return UIApplicationMain(argc, argv, nil, NSStringFromClass(PGClippedGeometryFixtureDelegate.class));
    }
}
