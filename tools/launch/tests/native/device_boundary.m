#import <XCTest/XCTest.h>
#import "PGSnapshotTree.h"
#import "PGScreenGrab.h"
#include <math.h>

static id PGTestFiniteNumber(double value)
{ return isfinite(value) ? @(value) : (id)NSNull.null; }

@implementation PGScreenGrab
+ (PGOperate *)scaleOperate:(PGOperate *)operate fromPixels:(CGSize)pixels toScreen:(CGSize)screen { return operate; }
@end

NSTimeInterval PGTestUptime;
NSString *PGTestLifecycleFailure;
NSInteger PGTestTerminateCount, PGTestLaunchCount;
NSInteger PGTestQueryMillis, PGTestInjectionMillis, PGTestTextMillis;
NSInteger PGTestInjectionFailures, PGTestTapCount;
NSInteger PGTestQueryFailures;
NSInteger PGTestQueryCount, PGTestElementSnapshotCount, PGTestElementSnapshotFailures;
NSInteger PGTestElementSnapshotExceptions, PGTestMatchingIdentifierCount, PGTestLongIdentifierCount;
NSInteger PGTestHittableReadCount, PGTestTextCount;
NSMutableArray<NSArray<NSNumber *> *> *PGTestInjectionPoints;
NSMutableArray<NSString *> *PGTestTypedTexts;
BOOL PGTestKeyboardPresent;
NSInteger PGTestStateReadCount, PGTestFailStateRead;
NSInteger PGTestBackgroundOnStateRead;
NSString *PGTestSnapshotFailure;
BOOL PGTestSnapshotOutside;
id PGTestCoveringControl;
NSArray<XCUIElement *> *PGTestElements;
NSArray *PGTestSnapshotNodes;
XCUIGestureVelocity const XCUIGestureVelocityFast = 1500;
NSMutableArray<NSDictionary *> *PGTestDrags;

void PGResetTestTransport(void)
{
    PGTestUptime = 100;
    PGTestLifecycleFailure = nil;
    PGTestTerminateCount = PGTestLaunchCount = 0;
    PGTestQueryMillis = PGTestInjectionMillis = PGTestTextMillis = 0;
    PGTestInjectionFailures = PGTestTapCount = 0;
    PGTestQueryFailures = 0;
    PGTestQueryCount = PGTestElementSnapshotCount = PGTestElementSnapshotFailures = 0;
    PGTestElementSnapshotExceptions = PGTestMatchingIdentifierCount = PGTestLongIdentifierCount = 0;
    PGTestHittableReadCount = PGTestTextCount = 0;
    PGTestInjectionPoints = [NSMutableArray array];
    PGTestTypedTexts = [NSMutableArray array];
    PGTestKeyboardPresent = YES;
    PGTestStateReadCount = PGTestFailStateRead = 0;
    PGTestBackgroundOnStateRead = 0;
    PGTestSnapshotFailure = nil;
    PGTestSnapshotOutside = NO;
    PGTestCoveringControl = nil;
    PGTestElements = @[];
    PGTestSnapshotNodes = @[];
    PGTestDrags = [NSMutableArray array];
}

static void PGInject(void)
{
    PGTestUptime += PGTestInjectionMillis / 1000.0;
    PGTestTapCount++;
    if(PGTestInjectionFailures > 0)
    {
        PGTestInjectionFailures--;
        @throw [NSException exceptionWithName:@"TransportFailure" reason:@"simulated injection failure" userInfo:nil];
    }
}

@implementation XCUIElement
- (instancetype)init
{
    self = [super init];
    if(self) _enabled = YES;
    return self;
}
- (BOOL)isHittable
{
    PGTestHittableReadCount++;
    @throw [NSException exceptionWithName:@"ForbiddenHittableRead" reason:@"binding must use attributes snapshots" userInfo:nil];
}
- (BOOL)waitForExistenceWithTimeout:(NSTimeInterval)timeout
{
    if(!self.exists) PGTestUptime += timeout;
    return self.exists;
}
- (id<XCUIElementSnapshot>)snapshotWithError:(NSError **)error
{
    PGTestElementSnapshotCount++;
    if(PGTestElementSnapshotExceptions > 0)
    {
        PGTestElementSnapshotExceptions--;
        @throw [NSException exceptionWithName:@"TransportFailure" reason:@"simulated attributes snapshot exception" userInfo:nil];
    }
    if(PGTestElementSnapshotFailures > 0)
    {
        PGTestElementSnapshotFailures--;
        if(error) *error = [NSError errorWithDomain:@"PGTestTransport" code:1 userInfo:nil];
        return nil;
    }
    return self.exists ? self : nil;
}
@end
@implementation XCUIElementQuery
- (NSUInteger)count { return self.allElementsBoundByIndex.count; }
- (NSArray<XCUIElement *> *)allElementsBoundByAccessibilityElement { return self.allElementsBoundByIndex; }
- (XCUIElement *)firstMatch { return self.allElementsBoundByIndex.firstObject; }
- (XCUIElementQuery *)matchingIdentifier:(NSString *)identifier
{
    PGTestMatchingIdentifierCount++;
    if(identifier.length > 128)
    {
        PGTestLongIdentifierCount++;
        @throw [NSException exceptionWithName:@"InvalidIdentifierQuery" reason:@"XCTest identifiers over 128 characters cannot be queried" userInfo:nil];
    }
    return [self matchingPredicate:[NSPredicate predicateWithFormat:@"identifier == %@", identifier]];
}
- (XCUIElementQuery *)matchingPredicate:(NSPredicate *)predicate
{
    XCUIElementQuery *query = [XCUIElementQuery new];
    query.allElementsBoundByIndex = [self.allElementsBoundByIndex filteredArrayUsingPredicate:predicate];
    return query;
}
@end
@implementation XCUIApplication
@synthesize state = _state;
- (instancetype)init
{
    self = [super init];
    if(self) self.frame = CGRectMake(0, 0, 390, 844);
    return self;
}
- (XCUIApplicationState)state
{
    PGTestStateReadCount++;
    if(PGTestStateReadCount == PGTestBackgroundOnStateRead) _state = XCUIApplicationStateRunningBackground;
    if(PGTestStateReadCount == PGTestFailStateRead)
        @throw [NSException exceptionWithName:@"TransportFailure" reason:@"simulated state read failure" userInfo:nil];
    return _state;
}
- (XCUIElementQuery *)descendantsMatchingType:(XCUIElementType)type
{
    PGTestQueryCount++;
    PGTestUptime += PGTestQueryMillis / 1000.0;
    if(PGTestQueryFailures > 0)
    {
        PGTestQueryFailures--;
        @throw [NSException exceptionWithName:@"TransportFailure" reason:@"simulated query failure" userInfo:nil];
    }
    XCUIElementQuery *query = [XCUIElementQuery new];
    query.allElementsBoundByIndex = type == XCUIElementTypeAny ? PGTestElements :
        [PGTestElements filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"elementType == %ld", (long)type]];
    return query;
}
- (XCUICoordinate *)coordinateWithNormalizedOffset:(CGVector)offset
{
    XCUICoordinate *coordinate = [XCUICoordinate new];
    CGRect frame = self.frame;
    return [coordinate coordinateWithOffset:CGVectorMake(frame.origin.x + frame.size.width * offset.dx,
                                                        frame.origin.y + frame.size.height * offset.dy)];
}
- (void)typeText:(NSString *)text
{
    PGTestTextCount++;
    [PGTestTypedTexts addObject:text ?: @""];
    PGTestUptime += PGTestTextMillis / 1000.0;
}
- (void)openURL:(NSURL *)url { PGInject(); }
- (void)pinchWithScale:(CGFloat)scale velocity:(CGFloat)velocity { PGInject(); }
- (void)terminate {
    PGTestTerminateCount++;
    if([PGTestLifecycleFailure isEqual:@"terminate"]) @throw [NSException exceptionWithName:@"TransportFailure" reason:@"simulated terminate failure" userInfo:nil];
    self.state = XCUIApplicationStateNotRunning;
}
- (void)launch {
    PGTestLaunchCount++;
    if([PGTestLifecycleFailure isEqual:@"launch"]) @throw [NSException exceptionWithName:@"TransportFailure" reason:@"simulated launch failure" userInfo:nil];
    self.state = XCUIApplicationStateRunningForeground;
}
- (void)activate { self.state = XCUIApplicationStateRunningForeground; }
@end
@implementation XCUICoordinate
{
    CGPoint _testPoint;
}
- (XCUICoordinate *)coordinateWithOffset:(CGVector)offset
{
    XCUICoordinate *coordinate = [XCUICoordinate new];
    coordinate->_testPoint = CGPointMake(_testPoint.x + offset.dx, _testPoint.y + offset.dy);
    return coordinate;
}
- (void)recordInjection
{
    [PGTestInjectionPoints addObject:@[@(_testPoint.x), @(_testPoint.y)]];
    PGInject();
}
- (void)tap { [self recordInjection]; }
- (void)doubleTap { [self recordInjection]; }
- (void)pressForDuration:(NSTimeInterval)duration { [self recordInjection]; }
- (void)recordDragTo:(XCUICoordinate *)other duration:(NSTimeInterval)duration velocity:(CGFloat)velocity
               hold:(NSTimeInterval)hold explicit:(BOOL)explicit
{
    [PGTestDrags addObject:@{@"start":@[PGTestFiniteNumber(_testPoint.x),PGTestFiniteNumber(_testPoint.y)],
        @"end":@[PGTestFiniteNumber(other->_testPoint.x),PGTestFiniteNumber(other->_testPoint.y)], @"press":@(duration),
        @"velocity":@(velocity), @"hold":@(hold), @"explicit_velocity":@(explicit)}];
    [self recordInjection];
}
- (void)pressForDuration:(NSTimeInterval)duration thenDragToCoordinate:(XCUICoordinate *)other
{ [self recordDragTo:other duration:duration velocity:0 hold:0 explicit:NO]; }
- (void)pressForDuration:(NSTimeInterval)duration thenDragToCoordinate:(XCUICoordinate *)other
           withVelocity:(XCUIGestureVelocity)velocity thenHoldForDuration:(NSTimeInterval)holdDuration
{ [self recordDragTo:other duration:duration velocity:velocity hold:holdDuration explicit:YES]; }
@end
@implementation XCUIDevice
+ (XCUIDevice *)sharedDevice { return [XCUIDevice new]; }
- (void)pressButton:(XCUIDeviceButton)button {}
@end

// Device snapshot acquisition alone is substituted. PGElementQuery and
// PGCommandPlayer still run their real selection, geometry and failure logic.
#ifndef PG_HOST_REAL_SNAPSHOT_TREE
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wincomplete-implementation"
@implementation PGSnapshotTree
+ (PGElementNode *)controlCoveringRect:(PGElementRect)rect inNodes:(NSArray<PGElementNode *> *)nodes
{
    return PGTestCoveringControl;
}
+ (NSArray<PGElementNode *> *)nodesByAddingHoles:(NSArray<PGElementNode *> *)holes toSnapshotNodes:(NSArray<PGElementNode *> *)snapshotNodes pixelSize:(CGSize)pixelSize screenSize:(CGSize)screenSize
{
    return snapshotNodes;
}
+ (NSArray<PGElementNode *> *)nodesFromApplication:(XCUIApplication *)application pageName:(NSString **)pageName outsideApp:(BOOL *)outsideApp
{
    PGTestUptime += PGTestQueryMillis / 1000.0;
    if(PGTestSnapshotFailure) @throw [NSException exceptionWithName:@"SnapshotTransportFailure" reason:PGTestSnapshotFailure userInfo:nil];
    if(outsideApp) *outsideApp = PGTestSnapshotOutside;
    return PGTestSnapshotNodes;
}
@end
#pragma clang diagnostic pop
#endif
