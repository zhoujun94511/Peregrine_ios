#import "PGStartupGate.h"
#import "PGEventLog.h"
#import "PGObservationTrace.h"

static const NSTimeInterval PGStartupGraceSeconds = 15;

@implementation PGStartupGate
{
    NSTimeInterval (^_clock)(void);
    NSTimeInterval _launchedAt;
    NSUInteger _launchGeneration;
    BOOL _armed;
    BOOL _waiting;
}

- (NSUInteger)launchGeneration
{
    return _launchGeneration;
}

- (instancetype)init
{
    return [self initWithClock:^NSTimeInterval { return NSProcessInfo.processInfo.systemUptime; }];
}

- (instancetype)initWithClock:(NSTimeInterval (^)(void))clock
{
    self = [super init];
    if(self != nil)
    {
        _clock = [clock copy];
        [self noteLaunch];
    }
    return self;
}

- (void)noteLaunch
{
    _launchGeneration += 1;
    _launchedAt = _clock();
    _armed = YES;
    _waiting = NO;
}

- (void)recordPhase:(NSString *)phase elapsed:(NSTimeInterval)elapsed
{
    [self.eventLog recordEventType:@"startup_readiness" fields:@{
        @"phase": phase, @"elapsed_ms": @((NSInteger)(MAX(0, elapsed) * 1000)),
        @"budget_ms": @((NSInteger)(PGStartupGraceSeconds * 1000))
    }];
    NSLog(@"startup readiness %@ %.2fs", phase, elapsed);
}

- (BOOL)hasControl:(NSArray<PGElementNode *> *)nodes
{
    // Snapshot images and containers can be marked clickable merely because
    // they have a frame. That alone does not make a launch logo a control.
    static NSSet<NSString *> *types;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // Plain StaticText is not interactive. A custom control may retain
        // that query type after this frame's visual evidence makes it eligible.
        types = [NSSet setWithArray:@[@"Button", @"Link", @"Cell", @"StaticText", @"TextField", @"SecureTextField",
            @"TextView", @"SearchField", @"Switch", @"Slider", @"Stepper", @"Picker", @"PickerWheel",
            @"DatePicker", @"CheckBox", @"RadioButton", @"PopUpButton", @"Tab", @"WebView",
            @"SegmentedControl", @"PageIndicator", @"TabBar", @"ToolbarButton", @"MenuItem",
            @"Table", @"TableView", @"CollectionView", @"ScrollView"]];
    });
    for(PGElementNode *node in [PGElementNode flattenedNodes:nodes])
    {
        if(!node.visible || node.rect.width <= 0 || node.rect.height <= 0) continue;
        if([types containsObject:node.type] && (node.clickable || node.interactive || node.scrollable)) return YES;
        if([node.type isEqual:@"Other"] && node.interactive && node.clickable &&
           (node.identifier.length > 0 || node.label.length > 0)) return YES;
    }
    return NO;
}

- (BOOL)shouldWaitForScreen:(PGStepScreen *)screen application:(XCUIApplication *)application
{
    if(self.eventLog.observationTrace)
        [self.eventLog traceKind:@"startup_input" payload:@{@"frame": [PGObservationTrace frameForScreen:screen]}];
    BOOL wait = [self evaluateScreen:screen application:application];
    [self.eventLog traceKind:@"startup_result" payload:@{@"wait": @(wait)}];
    return wait;
}

- (BOOL)evaluateScreen:(PGStepScreen *)screen application:(XCUIApplication *)application
{
    if(!_armed) return NO;
    NSTimeInterval elapsed = _clock() - _launchedAt;
    if(elapsed >= PGStartupGraceSeconds)
    {
        _armed = NO;
        [self recordPhase:@"expired" elapsed:elapsed];
        return NO;
    }
    if(screen.outside || screen.hierarchyUnread || screen.fingerprint == 0) return NO;
    NSArray<PGElementNode *> *nodes = screen.nodes;
    if(!screen.usePoints)
    {
        PGStepSnapshot *snapshot = [screen snapshotInApplication:application];
        if(snapshot.failure != nil || snapshot.outside || snapshot.elapsedMillis > 1500) return NO;
        nodes = snapshot.nodes;
    }
    if(nodes.count == 0) return NO;
    if([self hasControl:nodes])
    {
        _armed = NO;
        if(_waiting) [self recordPhase:@"controls_visible" elapsed:elapsed];
        return NO;
    }
    if(!_waiting) [self recordPhase:@"waiting" elapsed:elapsed];
    _waiting = YES;
    return YES;
}
@end
