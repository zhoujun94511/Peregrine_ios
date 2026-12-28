#import "PGLiveTargetBindingTests.h"
#import "PGOperatePlayer.h"
#import "PGExecutionPolicy.h"
#import "PGEventLog.h"
#import "PGSnapshotTree.h"
#import "PGActionFilter.h"
#import "PGOperateSelector.h"
#import "PGTargetReadiness.h"
#import "PGOutsideGate.h"
#import "PGElementGeometry.h"
#import "PGObservationTrace.h"
#import "PGHitTestEvidence.h"
#import "PGVisibilityEvidence.h"
#import "PGStepScreen.h"
#import "PGStubWatch.h"
#import "PGTreeIntegrity.h"
#import "PGObservationAdmission.h"
#import "PGOverlayGate.h"
#import "PGImageGate.h"
#import "PGRecoveryProbe.h"
#import "PGRecoveryIdentity.h"
#import "PGRecoveryLedger.h"
#import "PGExplorationFeedback.h"
#import "PGModel.h"
#import "PGExecutionReceipt.h"
#import <CoreFoundation/CoreFoundation.h>
#import <math.h>

// Opt-in transport fault boundary only. Start with a genuine fixture RPC and
// retain its reachable sibling; the synthetic parent/price text is deliberately
// not a claim that UIKit or the production Stub emitted malformed evidence.
static NSDictionary *PGIntegrityRawNode(NSArray *nodes, NSString *identifier)
{
    for(NSDictionary *node in nodes)
    {
        if([node[@"elem_info"][@"identifier"] isEqual:identifier]) return node;
        NSDictionary *found=PGIntegrityRawNode(node[@"children"],identifier);
        if(found) return found;
    }
    return nil;
}
@interface PGIntegrityFaultClient : PGStubClient
@property (nonatomic, copy) NSString *fault;
@property (nonatomic, copy) NSArray *receivedTree;
@property (nonatomic, copy) NSArray *faultTree;
@end
@implementation PGIntegrityFaultClient
- (void)fetchTreeOnPort:(NSInteger)port completion:(void (^)(NSArray *,NSError *))completion
{
    NSString *fault=self.fault;
    if([fault isEqual:@"unreceived"]) { self.faultTree=nil;completion(nil,[NSError errorWithDomain:@"FixtureTransport" code:1 userInfo:nil]);return; }
    [super fetchTreeOnPort:port completion:^(NSArray *tree,NSError *error) {
        self.receivedTree=tree;
        if(error || !tree || fault.length==0) {self.faultTree=tree;completion(tree,error);return;}
        NSDictionary *sibling=PGIntegrityRawNode(tree,@"hit.primary");
        if(!sibling) {completion(nil,[NSError errorWithDomain:@"FixtureMissingSibling" code:1 userInfo:nil]);return;}
        NSMutableDictionary *info=[@{@"type":@"Other",@"visible":@YES,
            @"rect":@{@"left":@20,@"top":@90,@"width":@200,@"height":@100}} mutableCopy];
        NSMutableDictionary *parent=[@{@"elem_info":info,@"children":@[
            @{@"elem_info":@{@"type":@"StaticText",@"visible":@YES,@"label":@"Subscribe premium $9.99 per month",
                @"rect":@{@"left":@30,@"top":@100,@"width":@160,@"height":@40}},@"children":@[]}]} mutableCopy];
        if([@[@"visibility",@"geometry",@"hit_test"] containsObject:fault]) info[fault]=@{};
        if([fault isEqual:@"children"]) parent[@"children"]=@42;
        self.faultTree=@[parent,sibling];completion(self.faultTree,nil);
    }];
}
@end

// Deliberately schedule a real process handoff during a synchronous phase log.
// This is an opt-in fixture fault, not a production logger or a fake app state.
@interface PGInjectionRaceLog : PGEventLog
@property (nonatomic, strong) XCUIApplication *application;
@property (nonatomic) BOOL triggered;
@property (nonatomic) BOOL backgroundObserved;
@end
@implementation PGInjectionRaceLog
- (void)recordEventType:(NSString *)type fields:(NSDictionary *)fields
{
    [super recordEventType:type fields:fields];
    if(!self.triggered && [type isEqual:@"action_phase"] && [fields[@"phase"] isEqual:@"inject_gesture"])
    {
        self.triggered = YES;
        [self.application.buttons[@"fixture.external.entry"] tap]; // Explicit fault setup.
        NSPredicate *background = [NSPredicate predicateWithBlock:^BOOL(id object, NSDictionary *bindings) {
            XCUIApplicationState state = self.application.state;
            return state == XCUIApplicationStateRunningBackground || state == XCUIApplicationStateRunningBackgroundSuspended;
        }];
        XCTNSPredicateExpectation *expectation = [[XCTNSPredicateExpectation alloc] initWithPredicate:background object:self.application];
        self.backgroundObserved = [XCTWaiter waitForExpectations:@[expectation] timeout:5] == XCTWaiterResultCompleted;
    }
}
@end

// A per-application coordinate decorator, never a swizzle or a fake hierarchy.
// All queries, attributes, snapshots and gestures still reach the real fixture.
// The exception case deliberately throws AFTER one genuine XCTest tap returns:
// an uncertain delivery must not cause a second injection at the stale point.
@interface PGLiveBindingInjection : NSObject
@property (nonatomic, assign) NSUInteger attempts;
@property (nonatomic, assign) BOOL throwAfterFirstTap;
@property (nonatomic, assign) BOOL didThrow;
@property (nonatomic, strong) NSMutableArray<NSArray<NSNumber *> *> *points;
@end
@implementation PGLiveBindingInjection
@end

@interface PGLiveBindingCoordinate : NSProxy
@property (nonatomic, strong) XCUICoordinate *target;
@property (nonatomic, strong) PGLiveBindingInjection *injection;
+ (XCUICoordinate *)wrap:(XCUICoordinate *)target injection:(PGLiveBindingInjection *)injection;
@end
@implementation PGLiveBindingCoordinate
+ (XCUICoordinate *)wrap:(XCUICoordinate *)target injection:(PGLiveBindingInjection *)injection
{
    PGLiveBindingCoordinate *proxy = [self alloc];
    proxy.target = target;
    proxy.injection = injection;
    return (XCUICoordinate *)proxy;
}
- (NSMethodSignature *)methodSignatureForSelector:(SEL)selector
{
    return [self.target methodSignatureForSelector:selector];
}
- (void)forwardInvocation:(NSInvocation *)invocation
{
    [invocation invokeWithTarget:self.target];
}
- (XCUICoordinate *)coordinateWithOffset:(CGVector)offset
{
    return [PGLiveBindingCoordinate wrap:[self.target coordinateWithOffset:offset] injection:self.injection];
}
- (void)tap
{
    self.injection.attempts += 1;
    CGPoint point = self.target.screenPoint;
    [self.injection.points addObject:@[@(point.x), @(point.y)]];
    [self.target tap];
    if(self.injection.throwAfterFirstTap && !self.injection.didThrow)
    {
        self.injection.didThrow = YES;
        [NSException raise:@"PGLiveBindingDeliveredTapException" format:@"Test fault after a real fixture tap"];
    }
}
@end

static void PGLiveBindingAppendRaw(id<XCUIElementSnapshot> snapshot, NSMutableArray<NSDictionary *> *nodes);

@interface PGLiveBindingApplication : XCUIApplication
@property (nonatomic, strong) PGLiveBindingInjection *injection;
@property (nonatomic, strong) NSMutableArray<NSArray<NSDictionary *> *> *inputSnapshots;
@property (nonatomic, strong) NSMutableArray<id<XCUIElementSnapshot>> *inputSnapshotObjects;
@end
@implementation PGLiveBindingApplication
- (id<XCUIElementSnapshot>)snapshotWithError:(NSError **)error
{
    id<XCUIElementSnapshot> snapshot = [super snapshotWithError:error];
    if(self.inputSnapshots && snapshot)
    {
        NSMutableArray *raw = [NSMutableArray array];
        PGLiveBindingAppendRaw(snapshot, raw);
        [self.inputSnapshots addObject:raw];
        [self.inputSnapshotObjects addObject:snapshot];
    }
    return snapshot;
}
- (XCUICoordinate *)coordinateWithNormalizedOffset:(CGVector)offset
{
    XCUICoordinate *coordinate = [super coordinateWithNormalizedOffset:offset];
    return self.injection ? [PGLiveBindingCoordinate wrap:coordinate injection:self.injection] : coordinate;
}
@end

// Offline conversion of the very same immutable public snapshots returned to
// Player. This object is never used for execution and issues no new UI query.
@interface PGLiveRetainedSnapshot : NSObject
@property (nonatomic, strong) id<XCUIElementSnapshot> snapshot;
@end
@implementation PGLiveRetainedSnapshot
- (id<XCUIElementSnapshot>)snapshotWithError:(NSError **)error
{
    if(error) *error = nil;
    return self.snapshot;
}
@end

static NSArray<NSNumber *> *PGLiveBindingRect(CGRect rect)
{
    return @[@(rect.origin.x), @(rect.origin.y), @(rect.size.width), @(rect.size.height)];
}

static CGRect PGLiveBindingFrame(NSDictionary *attributes)
{
    NSArray *frame = attributes[@"frame"];
    return frame.count == 4 ? CGRectMake([frame[0] doubleValue], [frame[1] doubleValue],
                                        [frame[2] doubleValue], [frame[3] doubleValue]) : CGRectZero;
}

static void PGLiveBindingAppendRawHierarchy(id<XCUIElementSnapshot> snapshot, NSMutableArray<NSDictionary *> *nodes,
    NSString *path, NSArray<NSDictionary *> *ancestors)
{
    [nodes addObject:@{@"identifier": snapshot.identifier ?: @"", @"label": snapshot.label ?: @"",
                      @"type": @(snapshot.elementType), @"enabled": @(snapshot.enabled), @"value": snapshot.value ?: NSNull.null,
                      @"frame": PGLiveBindingRect(snapshot.frame), @"path":path, @"ancestors":ancestors}];
    NSArray *next = [ancestors arrayByAddingObject:@{@"path":path, @"type":@(snapshot.elementType),
        @"identifier":snapshot.identifier ?: @"", @"frame":PGLiveBindingRect(snapshot.frame)}];
    NSUInteger index = 0;
    for(id<XCUIElementSnapshot> child in snapshot.children)
        PGLiveBindingAppendRawHierarchy(child, nodes, [path stringByAppendingFormat:@"/%lu", (unsigned long)index++], next);
}
static void PGLiveBindingAppendRaw(id<XCUIElementSnapshot> snapshot, NSMutableArray<NSDictionary *> *nodes)
{
    PGLiveBindingAppendRawHierarchy(snapshot, nodes, @"0", @[]);
}

static NSArray<PGElementNode *> *PGLiveBindingNodes(NSArray<PGElementNode *> *nodes, NSString *identifier, NSString *type)
{
    NSMutableArray *matches = [NSMutableArray array];
    for(PGElementNode *node in [PGElementNode flattenedNodes:nodes])
        if([node.identifier isEqual:identifier] && (!type || [node.type isEqual:type])) [matches addObject:node];
    return matches;
}

static NSUInteger PGAnonymousRawNavigationTexts(id<XCUIElementSnapshot> snapshot, BOOL inNavigation)
{
    inNavigation=inNavigation || snapshot.elementType==XCUIElementTypeNavigationBar;
    NSUInteger count=inNavigation && snapshot.elementType==XCUIElementTypeStaticText && snapshot.label.length>0 ? 1 : 0;
    for(id<XCUIElementSnapshot> child in snapshot.children) count+=PGAnonymousRawNavigationTexts(child,inNavigation);
    return count;
}

static NSArray<NSDictionary *> *PGLiveBindingRawNodes(NSArray<NSDictionary *> *nodes, NSString *identifier)
{
    return [nodes filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSDictionary *node, NSDictionary *bindings) {
        return [node[@"identifier"] isEqual:identifier];
    }]];
}

static NSArray<NSDictionary *> *PGLiveBindingNodeFields(NSArray<PGElementNode *> *nodes)
{
    NSMutableArray *fields = [NSMutableArray array];
    for(PGElementNode *node in [PGElementNode flattenedNodes:nodes])
        [fields addObject:@{@"identifier": node.identifier ?: @"", @"label": node.label ?: @"",
                           @"type": node.type ?: @"", @"path": node.path ?: @"", @"enabled": node.enabled ?: NSNull.null,
                           @"visibility":node.visibility.fields ?: (id)NSNull.null,
                           @"frame": @[@(node.rect.left), @(node.rect.top), @(node.rect.width), @(node.rect.height)]}];
    return fields;
}

@interface PGLiveBindingObservation : NSObject
@property (nonatomic, copy) NSArray<PGElementNode *> *nodes;
@property (nonatomic, copy) NSArray<NSDictionary *> *rawNodes;
@property (nonatomic, assign) CGRect frame;
@property (nonatomic, assign) BOOL outside;
@property (nonatomic, copy) NSDictionary *request;
@property (nonatomic, assign) NSTimeInterval readStartedAt;
@property (nonatomic, assign) NSTimeInterval readFinishedAt;
@property (nonatomic, assign) NSTimeInterval readStartedUptime;
@property (nonatomic, assign) NSTimeInterval readFinishedUptime;
- (NSString *)marker:(NSString *)identifier;
- (NSDictionary *)fields;
@end
@implementation PGLiveBindingObservation
- (NSString *)marker:(NSString *)identifier
{
    NSArray<PGElementNode *> *matches = PGLiveBindingNodes(self.nodes, identifier, @"StaticText");
    return matches.count == 1 ? matches.firstObject.label : nil;
}
- (NSDictionary *)fields
{
    return @{@"nodes": PGLiveBindingNodeFields(self.nodes), @"public_snapshot_attributes": self.rawNodes,
        @"frame": PGLiveBindingRect(self.frame), @"outside": @(self.outside), @"request": self.request ?: @{},
        @"read_started_unix": @(self.readStartedAt), @"read_finished_unix": @(self.readFinishedAt),
        @"read_started_uptime": @(self.readStartedUptime), @"read_finished_uptime": @(self.readFinishedUptime),
        @"readback": @{@"ack": [self marker:@"binding.applied"] ?: @"", @"revision": [self marker:@"binding.revision"] ?: @"",
                        @"instance": [self marker:@"binding.instance"] ?: @"", @"primary_generation": [self marker:@"binding.primaryGeneration"] ?: @""}};
}
@end

@interface PGLiveTargetBindingTests ()
@property (nonatomic, strong) PGLiveBindingApplication *fixture;
@property (nonatomic, strong) PGLiveBindingInjection *injection;
@property (nonatomic, copy) NSString *caseID;
@property (nonatomic, copy) NSString *reportCaseDirectory;
@property (nonatomic, strong) NSMutableDictionary *caseEvidence;
@property (nonatomic, strong) PGLiveBindingObservation *lastObservation;
@end

@implementation PGLiveTargetBindingTests
- (void)setUp
{
    [super setUp];
    NSString *bundleID = NSProcessInfo.processInfo.environment[@"PEREGRINE_BINDING_FIXTURE_BUNDLE_ID"];
    XCTSkipIf(bundleID.length == 0, @"Opt in with PEREGRINE_BINDING_FIXTURE_BUNDLE_ID; no app was queried or launched.");
    BOOL inputCase = [NSStringFromSelector(self.invocation.selector) isEqual:@"testInputReadinessUsesBoundedKeyboardWait"];
    if(inputCase)
        XCTSkipIf(![NSProcessInfo.processInfo.environment[@"PEREGRINE_INPUT_READINESS_FIXTURE"] isEqual:@"1"] ||
            ![bundleID isEqual:@"com.peregrine.InputReadinessFixture"], @"Requires dedicated input-readiness fixture opt-in; no target launched.");
    if([bundleID isEqual:@"com.peregrine.InputReadinessFixture"])
        XCTSkipIf(!inputCase, @"The input-readiness fixture is only for its dedicated test; no target launched.");
    BOOL verificationFeedbackCase = [NSStringFromSelector(self.invocation.selector) isEqual:@"testProtectedEntrySurvivesRecoveryVerification"];
    if(verificationFeedbackCase)
        XCTSkipIf(![NSProcessInfo.processInfo.environment[@"PEREGRINE_VERIFICATION_FEEDBACK_FIXTURE"] isEqual:@"1"] ||
            ![bundleID isEqual:@"com.peregrine.VerificationFeedbackFixture"], @"Requires dedicated verification-feedback fixture opt-in; no target launched.");
    if([bundleID isEqual:@"com.peregrine.VerificationFeedbackFixture"])
        XCTSkipIf(!verificationFeedbackCase, @"The verification-feedback fixture is only for its dedicated test; no target launched.");
    BOOL integrityCase = [NSStringFromSelector(self.invocation.selector) isEqual:@"testMalformedTreeQuarantineAndFreshCaptureRecovery"];
    if([NSStringFromSelector(self.invocation.selector) isEqual:@"testAnonymousContentRecoveryUsesFreshBodyRoles"])
        XCTSkipIf(![NSProcessInfo.processInfo.environment[@"PEREGRINE_ANONYMOUS_FIXTURE"] isEqual:@"1"] ||
            ![bundleID isEqual:@"com.peregrine.AnonymousRecoveryFixture"], @"Requires the dedicated anonymous-content fixture; no target launched.");
    BOOL sourceDiagnosticsCase = integrityCase || [NSStringFromSelector(self.invocation.selector) isEqual:@"testObservationSourceDiagnosticsMatchCapture"];
    if(integrityCase)
        XCTSkipIf(![NSProcessInfo.processInfo.environment[@"PEREGRINE_TREE_INTEGRITY_FIXTURE"] isEqual:@"1"],
                  @"Requires explicit integrity fault fixture opt-in; no target launched.");
    if(sourceDiagnosticsCase)
    {
        XCTSkipIf(![NSProcessInfo.processInfo.environment[@"PEREGRINE_SOURCE_DIAGNOSTICS_FIXTURE"] isEqual:@"1"] ||
                  ![NSProcessInfo.processInfo.environment[@"PEREGRINE_HIT_TEST_FIXTURE"] isEqual:@"1"],
                  @"Requires explicit source diagnostics and real hit fixture opt-in; no target launched.");
        XCTSkipIf(![bundleID isEqual:@"com.peregrine.SourceDiagnosticsFixture"], @"Only the dedicated source diagnostics fixture is permitted.");
    }
    if(@available(iOS 16.4, *)) { }
    else { XCTSkip(@"The fixture's direct URL protocol requires iOS 16.4+."); }
    self.continueAfterFailure = NO;
    self.caseID = NSUUID.UUID.UUIDString;
    self.caseEvidence = [@{@"case_id": self.caseID, @"passed": @NO, @"test": NSStringFromSelector(self.invocation.selector),
                           @"bundle_id": bundleID, @"scheme": @"peregrine-binding-fixture"} mutableCopy];
    NSString *reportDirectory = NSProcessInfo.processInfo.environment[@"PEREGRINE_BINDING_REPORT_DIR"];
    if(reportDirectory.length > 0)
        self.reportCaseDirectory = [reportDirectory stringByAppendingPathComponent:
            [NSString stringWithFormat:@"%@-%@", NSStringFromSelector(self.invocation.selector), self.caseID]];
    self.injection = [PGLiveBindingInjection new];
    self.injection.points = [NSMutableArray array];
    self.fixture = [[PGLiveBindingApplication alloc] initWithBundleIdentifier:bundleID];
    self.fixture.injection = self.injection;
    if([NSProcessInfo.processInfo.environment[@"PEREGRINE_GEOMETRY_FIXTURE"] isEqual:@"1"] ||
       [NSProcessInfo.processInfo.environment[@"PEREGRINE_HIT_TEST_FIXTURE"] isEqual:@"1"] || sourceDiagnosticsCase)
    {
        // Validate the installed fixture's embedded Stub. XCTest's build-path
        // overrides otherwise make the child load a sibling DerivedData image.
        NSMutableDictionary *environment = [self.fixture.launchEnvironment mutableCopy] ?: [NSMutableDictionary dictionary];
        for(NSString *key in @[@"DYLD_FRAMEWORK_PATH", @"DYLD_LIBRARY_PATH", @"DYLD_FALLBACK_FRAMEWORK_PATH",
                               @"DYLD_FALLBACK_LIBRARY_PATH", @"DYLD_VERSIONED_FRAMEWORK_PATH", @"__XCODE_BUILT_PRODUCTS_DIR_PATHS"])
            environment[key] = @"";
        if(sourceDiagnosticsCase)
        {
            environment[@"stubPort"] = @"11371";
            environment[@"PEREGRINE_SOURCE_DIAGNOSTICS_FIXTURE"] = @"1";
        }
        self.fixture.launchEnvironment = environment;
    }
    [self.fixture launch];
}

- (void)tearDown
{
    // Retain partial evidence on failed assertions as well. passed is installed
    // only at the end of runMode, after every behavior assertion has succeeded.
    if(self.caseEvidence)
    {
        self.caseEvidence[@"injection"] = @(self.injection.attempts);
        self.caseEvidence[@"points"] = self.injection.points ?: @[];
        if(self.lastObservation)
        {
            self.caseEvidence[@"last_readback"] = self.lastObservation.fields;
            for(NSArray<NSString *> *field in @[@[@"taps", @"binding.taps"], @[@"activations", @"binding.activations"], @[@"traps", @"binding.trapTaps"]])
            {
                NSString *value = [self.lastObservation marker:field[1]];
                if(value) self.caseEvidence[field[0]] = @(value.integerValue);
            }
        }
        [self attachJSON:self.caseEvidence name:@"evidence"];
    }
    // No SpringBoard, Safari, or other application proxy is ever constructed.
    [self.fixture terminate];
    self.fixture = nil;
    self.injection = nil;
    [super tearDown];
}

- (void)attachJSON:(id)object name:(NSString *)name
{
    NSError *error = nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:object options:NSJSONWritingPrettyPrinted error:&error];
    XCTAssertNotNil(data, @"Cannot serialize evidence %@: %@", name, error);
    if(self.reportCaseDirectory.length > 0)
    {
        NSString *directory = self.reportCaseDirectory;
        BOOL created = [NSFileManager.defaultManager createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:&error];
        XCTAssertTrue(created, @"Cannot create fixture report directory: %@", error);
        NSString *path = [directory stringByAppendingPathComponent:[name stringByAppendingPathExtension:@"json"]];
        XCTAssertTrue([data writeToFile:path options:NSDataWritingAtomic error:&error], @"Cannot write fixture evidence: %@", error);
    }
    XCTAttachment *attachment = [XCTAttachment attachmentWithData:data uniformTypeIdentifier:@"public.json"];
    attachment.name = name;
    attachment.lifetime = XCTAttachmentLifetimeKeepAlways;
    [self addAttachment:attachment];
}

- (PGLiveBindingObservation *)capture
{
    NSTimeInterval startedAt = NSDate.date.timeIntervalSince1970;
    NSTimeInterval startedUptime = NSProcessInfo.processInfo.systemUptime;
    BOOL outside = NO;
    // Production producer. Its normalized source nodes are passed unchanged to
    // Player; the extra public raw read only verifies mutation/enabled evidence.
    NSArray *nodes = [PGSnapshotTree nodesFromApplication:self.fixture pageName:nil outsideApp:&outside];
    NSError *error = nil;
    id<XCUIElementSnapshot> raw = [self.fixture snapshotWithError:&error];
    if(!raw || error) return nil;
    NSMutableArray *rawNodes = [NSMutableArray array];
    PGLiveBindingAppendRaw(raw, rawNodes);
    PGLiveBindingObservation *observation = [PGLiveBindingObservation new];
    observation.nodes = nodes;
    observation.rawNodes = rawNodes;
    observation.frame = raw.frame;
    observation.outside = outside;
    observation.readStartedAt = startedAt;
    observation.readStartedUptime = startedUptime;
    observation.readFinishedAt = NSDate.date.timeIntervalSince1970;
    observation.readFinishedUptime = NSProcessInfo.processInfo.systemUptime;
    self.lastObservation = observation;
    return observation;
}

- (PGLiveBindingObservation *)waitForObservation:(BOOL (^)(PGLiveBindingObservation *))condition name:(NSString *)name
{
    __block PGLiveBindingObservation *last = nil;
    NSPredicate *predicate = [NSPredicate predicateWithBlock:^BOOL(id object, NSDictionary *bindings) {
        last = [self capture];
        return last && condition(last);
    }];
    XCTNSPredicateExpectation *expectation = [[XCTNSPredicateExpectation alloc] initWithPredicate:predicate object:self.fixture];
    XCTWaiterResult result = [XCTWaiter waitForExpectations:@[expectation] timeout:10];
    if(last) [self attachJSON:last.fields name:name];
    XCTAssertEqual(result, XCTWaiterResultCompleted, @"Missing snapshot evidence for %@", name);
    XCTAssertNotNil(last);
    XCTAssertFalse(last.outside);
    XCTAssertEqual(self.fixture.state, XCUIApplicationStateRunningForeground);
    XCTAssertEqualObjects([last marker:@"binding.fixture"], @"PG live binding fixture v1");
    return last;
}

- (PGLiveBindingObservation *)applyMode:(NSString *)mode source:(NSString *)source
{
    NSString *token = NSUUID.UUID.UUIDString;
    NSURLComponents *url = [NSURLComponents new];
    url.scheme = @"peregrine-binding-fixture";
    url.host = @"mode";
    url.queryItems = @[[NSURLQueryItem queryItemWithName:@"mode" value:mode],
                       [NSURLQueryItem queryItemWithName:@"source" value:source],
                       [NSURLQueryItem queryItemWithName:@"token" value:token]];
    NSTimeInterval requestTime = NSDate.date.timeIntervalSince1970;
    NSTimeInterval requestUptime = NSProcessInfo.processInfo.systemUptime;
    NSDictionary *request = @{@"mode": mode, @"source": source, @"token": token, @"url": url.URL.absoluteString,
                              @"sent_unix": @(requestTime), @"sent_uptime": @(requestUptime)};
    self.caseEvidence[@"last_request"] = request;
    if(@available(iOS 16.4, *)) [self.fixture openURL:url.URL];
    NSString *ack = [NSString stringWithFormat:@"mode=%@;source=%@;token=%@", mode, source, token];
    // Both independent reads must contain this exact request token. A timeout
    // never substitutes for acknowledgement, and no stale source tree qualifies.
    PGLiveBindingObservation *observation = [self waitForObservation:^BOOL(PGLiveBindingObservation *observation) {
        NSArray *raw = PGLiveBindingRawNodes(observation.rawNodes, @"binding.applied");
        return [[observation marker:@"binding.applied"] isEqual:ack] && raw.count == 1 && [raw.firstObject[@"label"] isEqual:ack];
    } name:[@"ack-" stringByAppendingString:mode]];
    observation.request = request;
    [self attachJSON:observation.fields name:[@"request-readback-" stringByAppendingString:mode]];
    return observation;
}

- (void)verifyMutation:(NSString *)mode sourceNode:(PGElementNode *)source observation:(PGLiveBindingObservation *)mutation
{
    NSArray<PGElementNode *> *live = PGLiveBindingNodes(mutation.nodes, source.identifier, @"Button");
    NSArray<NSDictionary *> *raw = PGLiveBindingRawNodes(mutation.rawNodes, source.identifier);
    CGRect before = CGRectMake(source.rect.left, source.rect.top, source.rect.width, source.rect.height);
    if([mode isEqual:@"missing"])
    {
        XCTAssertEqual(live.count, 0u);
        XCTAssertEqual(raw.count, 0u);
    }
    else if([mode isEqual:@"duplicate"])
    {
        // Fail the setup if UIKit hid or collapsed a duplicate. The rejection
        // must exercise two real overlapping candidates, not a guessed fixture.
        XCTAssertEqual(live.count, 2u);
        XCTAssertEqual(raw.count, 2u);
        CGRect a = PGLiveBindingFrame(raw[0]), b = PGLiveBindingFrame(raw[1]);
        CGRect overlap = CGRectIntersection(a, b);
        XCTAssertFalse(CGRectIsEmpty(overlap) || CGRectIsNull(overlap));
        for(NSDictionary *node in raw)
        {
            XCTAssertEqualObjects(node[@"label"], @"Open A");
            XCTAssertTrue([node[@"enabled"] boolValue]);
        }
    }
    else
    {
        XCTAssertEqual(live.count, 1u);
        XCTAssertEqual(raw.count, 1u);
        NSDictionary *node = raw.firstObject;
        XCTAssertEqual([node[@"type"] unsignedIntegerValue], XCUIElementTypeButton);
        BOOL changedLabel = [mode isEqual:@"label"] || [mode isEqual:@"reuse"];
        NSString *expectedLabel = changedLabel ? @"Open B" : @"Open A";
        XCTAssertEqualObjects(live.firstObject.label, expectedLabel);
        XCTAssertEqualObjects(node[@"label"], expectedLabel);
        XCTAssertEqual([node[@"enabled"] boolValue], ![mode isEqual:@"disabled"]);
        CGRect after = PGLiveBindingFrame(node);
        if([mode isEqual:@"move"])
            XCTAssertTrue(CGRectIsEmpty(CGRectIntersection(before, after)));
        else if([mode isEqual:@"jitter"])
        {
            XCTAssertEqualWithAccuracy(after.origin.x - before.origin.x, 4, 0.1);
            XCTAssertEqualWithAccuracy(after.origin.y - before.origin.y, 3, 0.1);
        }
        else XCTAssertTrue(CGRectEqualToRect(before, after));
    }
    if([mode isEqual:@"move"] || [mode isEqual:@"missing"])
    {
        NSArray *traps = PGLiveBindingRawNodes(mutation.rawNodes, @"binding.oldPointTrap");
        XCTAssertEqual(traps.count, 1u);
        XCTAssertTrue(CGRectEqualToRect(before, PGLiveBindingFrame(traps.firstObject)));
        XCTAssertTrue([traps.firstObject[@"enabled"] boolValue]);
    }
}

- (NSArray<NSDictionary *> *)eventsFromLog:(PGEventLog *)log actionID:(NSString *)actionID
{
    [log finish];
    NSError *error = nil;
    NSString *text = [NSString stringWithContentsOfFile:log.filePath encoding:NSUTF8StringEncoding error:&error];
    XCTAssertNotNil(text, @"Missing production event log: %@", error);
    NSMutableArray *events = [NSMutableArray array];
    for(NSString *line in [text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet])
    {
        if(line.length == 0) continue;
        NSDictionary *event = [NSJSONSerialization JSONObjectWithData:[line dataUsingEncoding:NSUTF8StringEncoding] options:0 error:&error];
        XCTAssertNotNil(event, @"Invalid production event: %@", error);
        if([event[@"action_id"] isEqual:actionID] || [event[@"action"][@"action_id"] isEqual:actionID])
            [events addObject:event];
    }
    return events;
}

- (void)runMode:(NSString *)mode source:(NSString *)source accepts:(BOOL)accepts injectionException:(BOOL)injectionException
{
    self.caseEvidence[@"mode"] = mode;
    self.caseEvidence[@"source_mode"] = source;
    self.caseEvidence[@"expected_taps"] = @(accepts || injectionException ? 1 : 0);
    PGLiveBindingObservation *original = [self applyMode:@"reset" source:source];
    self.caseEvidence[@"source"] = original.fields;
    NSString *identifier = @"primary";
    if([source isEqual:@"underscore"]) identifier = @"_primary_action";
    if([source isEqual:@"longID"]) identifier = [@"primary." stringByPaddingToLength:192 withString:@"abcdef0123456789." startingAtIndex:0];
    NSArray<PGElementNode *> *targets = PGLiveBindingNodes(original.nodes, identifier, @"Button");
    XCTAssertEqual(targets.count, 1u);
    PGElementNode *sourceNode = targets.firstObject;
    XCTAssertEqualObjects(sourceNode.label, @"Open A");
    NSArray *rawSource = PGLiveBindingRawNodes(original.rawNodes, identifier);
    self.caseEvidence[@"source_selected_attrs"] = rawSource;
    XCTAssertEqual(rawSource.count, 1u);
    XCTAssertTrue([rawSource.firstObject[@"enabled"] boolValue]);
    if([source isEqual:@"longID"]) XCTAssertGreaterThan(sourceNode.identifier.length, 128u);
    // The production operation is constructed BEFORE mutation. Do not replace
    // nodes/rect/identity with the mutation observation before calling Player.
    PGOperate *operate = [PGOperate clickOnNode:sourceNode];
    operate.actionID = [@"live-binding-" stringByAppendingString:NSUUID.UUID.UUIDString];
    NSDictionary *sourceAction = [operate dictionary];
    self.caseEvidence[@"source_action"] = sourceAction;
    [self attachJSON:@{@"snapshot": original.fields, @"operate": sourceAction} name:@"source-before-mutation"];

    PGLiveBindingObservation *mutation = [self applyMode:mode source:source];
    self.caseEvidence[@"mutation"] = mutation.fields;
    self.caseEvidence[@"mutation_selected_attrs"] = PGLiveBindingRawNodes(mutation.rawNodes, identifier);
    XCTAssertEqualObjects([original marker:@"binding.instance"], [mutation marker:@"binding.instance"], @"URL mutation relaunched the app");
    XCTAssertEqual([[mutation marker:@"binding.revision"] integerValue], [[original marker:@"binding.revision"] integerValue] + 1);
    XCTAssertEqual([[mutation marker:@"binding.primaryGeneration"] integerValue],
                   [[original marker:@"binding.primaryGeneration"] integerValue] + ([mode isEqual:@"reuse"] ? 1 : 0));
    [self verifyMutation:mode sourceNode:sourceNode observation:mutation];
    for(NSString *marker in @[@"binding.taps", @"binding.activations", @"binding.trapTaps"])
        XCTAssertEqualObjects([mutation marker:marker], @"0");
    XCTAssertEqual(self.injection.attempts, 0u);
    XCTAssertEqualObjects([operate dictionary], sourceAction);

    NSString *directory = self.reportCaseDirectory;
    if(directory.length == 0) directory = [NSTemporaryDirectory() stringByAppendingPathComponent:operate.actionID];
    PGEventLog *log = [[PGEventLog alloc] initWithDirectory:directory];
    // A real case keeps noteStepFailed observable (an empty schedule ignores it).
    PGCaseSchedule *cases = [[PGCaseSchedule alloc] initWithCases:@[@{@"name": @"binding", @"timeout": @60}]];
    PGExecutionPolicy *policy = [[PGExecutionPolicy alloc] initWithAllowsRestart:NO];
    self.injection.throwAfterFirstTap = injectionException;
    PGOperateResult result = [PGOperatePlayer traceOperate:operate nodes:original.nodes inApp:self.fixture
        cases:cases log:log timeoutMillis:30000 resolveElement:YES screen:original.frame.size policy:policy];
    self.caseEvidence[@"result"] = @(result);
    self.caseEvidence[@"injection_exception_delivered"] = @(self.injection.didThrow);
    NSArray<NSDictionary *> *events = [self eventsFromLog:log actionID:operate.actionID];
    self.caseEvidence[@"events"] = events;
    NSArray *bindings = [events filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"event_type == %@", @"target_binding"]];
    NSArray *ends = [events filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"event_type == %@", @"action_end"]];
    if(bindings.count == 1)
    {
        self.caseEvidence[@"binding_result"] = bindings.firstObject[@"result"];
        self.caseEvidence[@"binding_reason"] = bindings.firstObject[@"reason"];
    }
    if(ends.count == 1) self.caseEvidence[@"result_name"] = ends.firstObject[@"result"];
    [self attachJSON:events name:@"production-events"];
    [self attachJSON:@{@"result": @(result), @"attempts": @(self.injection.attempts), @"points": self.injection.points,
                      @"injection_exception_delivered": @(self.injection.didThrow), @"case_failures": @(cases.failCount)} name:@"execution-result"];
    NSUInteger expectedTaps = accepts || injectionException ? 1 : 0;
    PGLiveBindingObservation *after = [self waitForObservation:^BOOL(PGLiveBindingObservation *observation) {
        // For positives wait for delivered events, then assert EXACT counts.
        // Negatives also assert the decorator saw zero injection attempts.
        return [[observation marker:@"binding.taps"] integerValue] >= (NSInteger)expectedTaps &&
               [[observation marker:@"binding.activations"] integerValue] >= (NSInteger)expectedTaps;
    } name:@"after-player"];
    XCTAssertEqualObjects([after marker:@"binding.applied"], [mutation marker:@"binding.applied"]);
    XCTAssertEqualObjects([after marker:@"binding.instance"], [original marker:@"binding.instance"]);
    XCTAssertEqual(self.injection.attempts, expectedTaps, @"No old-coordinate fallback or repeat injection is permitted");
    XCTAssertEqualObjects([after marker:@"binding.taps"], [@(expectedTaps) stringValue]);
    XCTAssertEqualObjects([after marker:@"binding.activations"], [@(expectedTaps) stringValue]);
    XCTAssertEqualObjects([after marker:@"binding.trapTaps"], @"0");

    XCTAssertEqual(bindings.count, 1u, @"Must execute the production semantic binding path");
    XCTAssertEqual(ends.count, 1u);
    XCTAssertEqualObjects(bindings.firstObject[@"result"], expectedTaps ? @"verified" : @"rejected");
    NSDictionary *reasons = @{@"move": @"geometry_changed", @"missing": @"target_missing", @"label": @"identity_changed",
                              @"reuse": @"identity_changed", @"disabled": @"disabled", @"duplicate": @"ambiguous_target"};
    XCTAssertEqualObjects(bindings.firstObject[@"reason"], expectedTaps ? @"verified" : reasons[mode]);
    if(injectionException)
    {
        XCTAssertTrue(self.injection.didThrow, @"The controlled post-delivery exception was not exercised");
        XCTAssertEqual(result, PGOperateResultExecutionFailed);
        XCTAssertEqual(cases.failCount, 1);
        XCTAssertEqualObjects(ends.firstObject[@"timing"][@"failure_phase"], @"inject_gesture");
    }
    else if(accepts)
    {
        XCTAssertEqual(result, PGOperateResultSuccess);
        XCTAssertEqual(cases.failCount, 0);
    }
    else XCTAssertEqual(result, PGOperateResultTargetNotFound);
    if(expectedTaps)
    {
        CGRect fresh = PGLiveBindingFrame(PGLiveBindingRawNodes(mutation.rawNodes, identifier).firstObject);
        NSArray<NSNumber *> *point = self.injection.points.firstObject;
        XCTAssertEqualWithAccuracy(point[0].doubleValue, CGRectGetMidX(fresh), 0.1);
        XCTAssertEqualWithAccuracy(point[1].doubleValue, CGRectGetMidY(fresh), 0.1);
    }
    NSDictionary *summary = @{@"test": NSStringFromSelector(self.invocation.selector), @"mode": mode, @"source": source,
        @"passed": @YES, @"bundle_id": NSProcessInfo.processInfo.environment[@"PEREGRINE_BINDING_FIXTURE_BUNDLE_ID"],
        @"scheme": @"peregrine-binding-fixture", @"action_id": operate.actionID, @"result": @(result),
        @"result_name": ends.firstObject[@"result"], @"injection": @(self.injection.attempts),
        @"expected_taps": @(expectedTaps), @"taps": @([[after marker:@"binding.taps"] integerValue]),
        @"activations": @([[after marker:@"binding.activations"] integerValue]),
        @"trap_taps": @([[after marker:@"binding.trapTaps"] integerValue]), @"injection_attempts": @(self.injection.attempts),
        @"traps": @([[after marker:@"binding.trapTaps"] integerValue]),
        @"injection_exception_delivered": @(self.injection.didThrow), @"points": self.injection.points,
        @"binding_result": bindings.firstObject[@"result"], @"binding_reason": bindings.firstObject[@"reason"],
        @"source_revision": [original marker:@"binding.revision"], @"mutation_revision": [mutation marker:@"binding.revision"],
        @"mutation_ack": [mutation marker:@"binding.applied"], @"instance": [original marker:@"binding.instance"]};
    [self attachJSON:summary name:@"summary"];
    self.caseEvidence[@"summary"] = summary;
    self.caseEvidence[@"passed"] = @YES;
}


- (void)testStubEnabledSourceContract
{
    PGLiveBindingObservation *reset = [self applyMode:@"reset" source:@"normal"];
    PGLiveBindingObservation *observation = [self waitForObservation:^BOOL(PGLiveBindingObservation *current) {
        return [current marker:@"binding.stubContract"].length > 0;
    } name:@"stub-enabled-source-observation"];
    NSString *marker = [observation marker:@"binding.stubContract"];
    self.caseEvidence[@"stub_contract_marker"] = marker;
    self.caseEvidence[@"stub_contract_observation"] = observation.fields;
    XCTAssertEqualObjects([observation marker:@"binding.applied"], [reset marker:@"binding.applied"]);
    NSArray<NSDictionary *> *rawMarkers = PGLiveBindingRawNodes(observation.rawNodes, @"binding.stubContract");
    XCTAssertEqual(rawMarkers.count, 1u);
    XCTAssertEqualObjects(rawMarkers.firstObject[@"label"], marker, @"Both real snapshot reads must preserve the entire contract JSON");

    NSError *error = nil;
    id decoded = [NSJSONSerialization JSONObjectWithData:[marker dataUsingEncoding:NSUTF8StringEncoding] options:0 error:&error];
    self.caseEvidence[@"stub_contract"] = decoded ?: NSNull.null;
    self.caseEvidence[@"stub_contract_parse_error"] = error.localizedDescription ?: @"";
    XCTAssertNil(error);
    XCTAssertTrue([decoded isKindOfClass:NSDictionary.class]);
    NSDictionary *contract = [decoded isKindOfClass:NSDictionary.class] ? decoded : nil;
    XCTAssertEqualObjects(contract[@"version"], @1);
    XCTAssertEqualObjects(contract[@"producer"], @"PGStub.propertiesForView:");
    NSDictionary *cases = contract[@"cases"];
    XCTAssertTrue([cases isKindOfClass:NSDictionary.class]);
    NSDictionary *expected = @{
        @"control_true": @YES, @"control_false": @NO,
        @"view_unknown": NSNull.null, @"not_enabled_trait": @NO,
        @"disabled_control_label": @NO, @"enabled_control_label": NSNull.null
    };
    XCTAssertEqualObjects([cases.allKeys sortedArrayUsingSelector:@selector(compare:)], [expected.allKeys sortedArrayUsingSelector:@selector(compare:)]);
    for(NSString *name in expected)
    {
        NSDictionary *fields = cases[name];
        XCTAssertTrue([fields isKindOfClass:NSDictionary.class], @"Missing raw producer fields for %@", name);
        XCTAssertEqualObjects(fields[@"identifier"], name);
        XCTAssertTrue([fields[@"type"] isKindOfClass:NSString.class]);
        id value = fields[@"enabled"];
        if(expected[name] == NSNull.null)
        {
            XCTAssertNil(value, @"%@ must omit enabled; null, false and manufactured true are not unknown", name);
        }
        else
        {
            BOOL boolean = [value isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID();
            XCTAssertTrue(boolean, @"%@ must carry a JSON boolean, not a numeric/string substitute: %@", name, value);
            XCTAssertEqualObjects(value, expected[name]);
        }
    }
    NSDictionary *inputs = contract[@"inputs"];
    XCTAssertTrue([inputs isKindOfClass:NSDictionary.class]);
    NSDictionary *expectedInputs = @{
        @"disabled_parent_enabled": @NO, @"disabled_label_has_not_enabled_trait": @NO,
        @"enabled_parent_enabled": @YES, @"enabled_label_has_not_enabled_trait": @NO,
        @"trait_view_is_control": @NO, @"trait_view_has_not_enabled_trait": @YES
    };
    for(NSString *name in expectedInputs) XCTAssertEqualObjects(inputs[name], expectedInputs[name], @"Invalid UIKit precondition: %@", name);
    XCTAssertEqual(self.injection.attempts, 0u);
    XCTAssertEqualObjects([observation marker:@"binding.taps"], @"0");
    XCTAssertEqualObjects([observation marker:@"binding.activations"], @"0");
    XCTAssertEqualObjects([observation marker:@"binding.trapTaps"], @"0");
    NSDictionary *summary = @{
        @"passed": @YES, @"test": NSStringFromSelector(self.invocation.selector),
        @"contract_cases": @(cases.count), @"stub_contract": contract,
        @"injection": @(self.injection.attempts), @"taps": @0, @"activations": @0, @"traps": @0
    };
    [self attachJSON:summary name:@"summary"];
    self.caseEvidence[@"summary"] = summary;
    self.caseEvidence[@"passed"] = @YES;
}

- (void)testDisabledSourceIsNotPlannedAndEnabledRefreshBecomesReachable
{
    PGLiveBindingObservation *original=[self applyMode:@"reset" source:@"normal"];
    PGLiveBindingObservation *disabled=[self applyMode:@"disabled" source:@"normal"];
    PGElementNode *off=PGLiveBindingNodes(disabled.nodes,@"primary",@"Button").firstObject;
    XCTAssertEqualObjects(off.enabled,@NO);
    XCTAssertFalse([PGActionFilter includeNode:off kind:PGActionFilterEnabled visits:0]);
    PGOperateSelector *selector=[[PGOperateSelector alloc] initWithKind:PGAgentKindSataRL];
    selector.target=@"primary"; selector.space=disabled.frame.size;
    PGOperate *rejected=[selector operateForNodes:disabled.nodes activity:@"Fixture" reward:0];
    XCTAssertEqualObjects(rejected.act,@"BACK",@"No disabled target may be planned; preserve safe ordinary fallback");
    XCTAssertEqual(self.injection.attempts,0u);
    XCTAssertEqualObjects([disabled marker:@"binding.taps"],@"0");
    PGLiveBindingObservation *enabled=[self applyMode:@"normal" source:@"normal"];
    PGElementNode *on=PGLiveBindingNodes(enabled.nodes,@"primary",@"Button").firstObject;
    XCTAssertEqualObjects(on.enabled,@YES);
    XCTAssertEqualObjects([original marker:@"binding.instance"],[enabled marker:@"binding.instance"]);
    XCTAssertTrue([PGActionFilter includeNode:on kind:PGActionFilterEnabled visits:0]);
    PGOperate *operate=[selector operateForNodes:enabled.nodes activity:@"Fixture" reward:0];
    XCTAssertEqualObjects(operate.act,@"CLICK"); XCTAssertEqual(operate.rect.left,on.rect.left); XCTAssertEqual(operate.rect.top,on.rect.top);
    PGTargetReadiness *ready=[PGTargetReadiness new];
    XCTAssertEqual([ready prepareOperate:operate sourceNodes:enabled.nodes observedNodes:enabled.nodes activity:@"Fixture" readable:YES now:1],PGTargetReadinessWait);
    PGLiveBindingObservation *fresh=[self capture];
    XCTAssertEqualObjects([fresh marker:@"binding.applied"],[enabled marker:@"binding.applied"]);
    XCTAssertEqual([ready prepareOperate:operate sourceNodes:enabled.nodes observedNodes:fresh.nodes activity:@"Fixture" readable:YES now:1.1],PGTargetReadinessReady);
    XCTAssertEqualObjects(operate.queryIdentifier,@"primary");
    operate.actionID=[@"enabled-live-" stringByAppendingString:NSUUID.UUID.UUIDString];
    NSString *directory=self.reportCaseDirectory ?: NSTemporaryDirectory();
    PGEventLog *log=[[PGEventLog alloc] initWithDirectory:directory];
    PGOperateResult result=[PGOperatePlayer traceOperate:operate nodes:fresh.nodes inApp:self.fixture cases:[[PGCaseSchedule alloc] initWithCases:@[]] log:log timeoutMillis:30000 resolveElement:YES screen:fresh.frame.size policy:[[PGExecutionPolicy alloc] initWithAllowsRestart:NO]];
    NSArray *events=[self eventsFromLog:log actionID:operate.actionID];
    XCTAssertEqual(result,PGOperateResultSuccess);
    PGLiveBindingObservation *after=[self waitForObservation:^BOOL(PGLiveBindingObservation *o){return [[o marker:@"binding.activations"] integerValue]>=1;} name:@"enabled-after-execution"];
    XCTAssertEqual(self.injection.attempts,1u);
    XCTAssertEqualObjects([after marker:@"binding.taps"],@"1"); XCTAssertEqualObjects([after marker:@"binding.activations"],@"1"); XCTAssertEqualObjects([after marker:@"binding.trapTaps"],@"0");
    self.caseEvidence[@"disabled_observation"]=disabled.fields; self.caseEvidence[@"enabled_observation"]=enabled.fields;
    self.caseEvidence[@"events"]=events; self.caseEvidence[@"disabled_plan"]=rejected.dictionary; self.caseEvidence[@"enabled_plan"]=operate.dictionary;
    [self attachJSON:@{@"passed":@YES,@"test":NSStringFromSelector(self.invocation.selector),@"disabled_planned_taps":@0,@"reenabled_injection":@1,@"taps":@1,@"activations":@1,@"traps":@0} name:@"summary"];
    self.caseEvidence[@"passed"]=@YES;
}

- (void)testDisabledRefreshCancelsBeforeInjection
{
    PGLiveBindingObservation *source=[self applyMode:@"reset" source:@"normal"];
    PGElementNode *target=PGLiveBindingNodes(source.nodes,@"primary",@"Button").firstObject;
    XCTAssertEqualObjects(target.enabled,@YES);
    PGOperate *operate=[PGOperate clickOnNode:target]; PGTargetReadiness *ready=[PGTargetReadiness new];
    XCTAssertEqual([ready prepareOperate:operate sourceNodes:source.nodes observedNodes:source.nodes activity:@"Fixture" readable:YES now:1],PGTargetReadinessWait);
    PGLiveBindingObservation *disabled=[self applyMode:@"disabled" source:@"normal"];
    PGTargetReadinessStatus result=PGTargetReadinessWait;
    for(NSUInteger i=0;i<3;i++)
    {
        PGLiveBindingObservation *current=[self capture];
        XCTAssertEqualObjects([current marker:@"binding.applied"],[disabled marker:@"binding.applied"]);
        XCTAssertEqualObjects(PGLiveBindingNodes(current.nodes,@"primary",@"Button").firstObject.enabled,@NO);
        result=[ready prepareOperate:operate sourceNodes:source.nodes observedNodes:current.nodes activity:@"Fixture" readable:YES now:1.1+i*.1];
        if(result==PGTargetReadinessCancelled) break;
    }
    XCTAssertEqual(result,PGTargetReadinessCancelled);
    XCTAssertEqual(self.injection.attempts,0u);
    XCTAssertEqualObjects([self.lastObservation marker:@"binding.taps"],@"0");
    XCTAssertEqualObjects([self.lastObservation marker:@"binding.activations"],@"0");
    self.caseEvidence[@"source"]=source.fields; self.caseEvidence[@"disabled"]=disabled.fields;
    self.caseEvidence[@"readiness_result"]=@(result);
    [self attachJSON:@{@"passed":@YES,@"test":NSStringFromSelector(self.invocation.selector),@"injection":@0,@"taps":@0,@"activations":@0,@"traps":@0,@"readiness_cancelled":@YES} name:@"summary"];
    self.caseEvidence[@"passed"]=@YES;
}

- (void)testMovedTargetRejectsWithoutOldCoordinateTap { [self runMode:@"move" source:@"normal" accepts:NO injectionException:NO]; }
- (void)testMissingTargetRejectsWithoutOldCoordinateTap { [self runMode:@"missing" source:@"normal" accepts:NO injectionException:NO]; }
- (void)testChangedLabelRejects { [self runMode:@"label" source:@"normal" accepts:NO injectionException:NO]; }
- (void)testReusedIdentifierRejects { [self runMode:@"reuse" source:@"normal" accepts:NO injectionException:NO]; }
- (void)testDisabledTargetRejects { [self runMode:@"disabled" source:@"normal" accepts:NO injectionException:NO]; }
- (void)testOverlappingDuplicatesReject { [self runMode:@"duplicate" source:@"normal" accepts:NO injectionException:NO]; }
- (void)testUnchangedTargetTapsOnce { [self runMode:@"normal" source:@"normal" accepts:YES injectionException:NO]; }
- (void)testSlightJitterUsesFreshCenterAndTapsOnce { [self runMode:@"jitter" source:@"normal" accepts:YES injectionException:NO]; }
- (void)testLiteralUnderscoreIdentifierTapsOnce { [self runMode:@"underscore" source:@"underscore" accepts:YES injectionException:NO]; }
- (void)testLongIdentifierTapsOnce { [self runMode:@"longID" source:@"longID" accepts:YES injectionException:NO]; }
- (void)testDeliveredInjectionExceptionDoesNotTapTwice { [self runMode:@"normal" source:@"normal" accepts:NO injectionException:YES]; }
- (void)testSystemDocumentPickerRemainsOutsideOrdinaryExploration
{
    XCTSkipIf(![NSProcessInfo.processInfo.environment[@"PEREGRINE_DOCUMENT_FIXTURE"] isEqual:@"1"], @"Requires the standalone platform document picker fixture.");
    XCUIElement *entry = self.fixture.buttons[@"fixture.documents.open"];
    XCTAssertTrue([entry waitForExistenceWithTimeout:5]);
    [entry tap]; // Explicit fixture setup, never a content selection.
    __block PGLiveBindingObservation *observed = nil;
    NSPredicate *ready = [NSPredicate predicateWithBlock:^BOOL(id object, NSDictionary *bindings) {
        observed = [self capture];
        return PGLiveBindingRawNodes(observed.rawNodes, @"FullDocumentManagerViewControllerNavigationBar").count > 0;
    }];
    XCTNSPredicateExpectation *expectation = [[XCTNSPredicateExpectation alloc] initWithPredicate:ready object:self.fixture];
    XCTWaiterResult waited = [XCTWaiter waitForExpectations:@[expectation] timeout:10];
    if(observed) [self attachJSON:observed.fields name:@"platform-document-snapshot"];
    XCTAssertEqual(waited, XCTWaiterResultCompleted, @"The platform NavigationBar identifier must be verified from actual public snapshots.");
    NSString *page = nil; BOOL outside = NO;
    NSArray *nodes = [PGSnapshotTree nodesFromApplication:self.fixture pageName:&page outsideApp:&outside];
    [self attachJSON:@{@"page":page ?: @"", @"outside":@(outside), @"nodes":PGLiveBindingNodeFields(nodes)} name:@"document-conversion"];
    XCTAssertTrue(outside);
    XCTAssertEqualObjects(page, @"Peregrine.SystemDocumentPicker");
    PGStepScreen *screen = [PGStepScreen new]; screen.nodes = nodes; screen.source = @"snapshot";
    screen.activity = page; screen.outside = outside; screen.screenSize = self.fixture.frame.size;
    PGOutsideGate *gate = [PGOutsideGate new];
    XCTAssertEqual([gate decisionForScreen:screen].action, PGOverlayActionForeground);
    PGExecutionPolicy *policy = [[PGExecutionPolicy alloc] initWithAllowsRestart:NO];
    [policy holdForScene:@"outside"];
    for(PGElementNode *node in [PGElementNode flattenedNodes:nodes])
        if(node.clickable) XCTAssertNotNil([policy denialForOperate:[PGOperate clickOnNode:node] nodes:nodes foreground:YES resolveElement:NO]);
    PGStepSnapshot *snapshot = [PGStepSnapshot new]; snapshot.nodes = nodes; snapshot.pageName = page; snapshot.outside = outside;
    PGOperate *dismiss = [gate dismissCoveringScreen:screen.screenSize snapshot:snapshot];
    XCTAssertEqualObjects(dismiss.act, @"CLICK");
    XCTAssertEqualObjects(dismiss.actionID, @"DISMISS");
    XCTAssertEqual(dismiss.rect.width, 1);
    XCTAssertEqual(dismiss.rect.height, 1);
    [policy authorizeCoverDismissal:dismiss];
    PGEventLog *log = [[PGEventLog alloc] initWithDirectory:self.reportCaseDirectory];
    PGOperateResult result = [PGOperatePlayer traceOperate:dismiss nodes:nodes inApp:self.fixture cases:nil log:log timeoutMillis:8000 resolveElement:NO screen:screen.screenSize policy:policy];
    [log finish];
    XCTAssertEqual(result, PGOperateResultSuccess);
    XCTAssertTrue([entry waitForExistenceWithTimeout:5] && entry.hittable);
    [self attachJSON:@{@"passed":@YES,@"test":NSStringFromSelector(self.invocation.selector),@"ordinary_content_injections":@0,@"explicit_fixture_entry_taps":@1,@"dedicated_dismissals":@1} name:@"summary"];
    self.caseEvidence[@"passed"] = @YES;
}

- (void)testForegroundHandoffDuringDiagnosticPreventsInjection
{
    XCTSkipIf(![NSProcessInfo.processInfo.environment[@"PEREGRINE_INJECTION_FIXTURE"] isEqual:@"1"], @"Requires the standalone external-return fixture.");
    PGLiveBindingObservation *source = [self capture];
    NSArray<PGElementNode *> *targets = PGLiveBindingNodes(source.nodes,@"fixture.ordinary.entry",@"Button");
    XCTAssertEqual(targets.count,1u);
    PGOperate *operate = [PGOperate clickOnNode:targets.firstObject]; operate.actionID = @"diagnostic-handoff-negative";
    PGInjectionRaceLog *log = [[PGInjectionRaceLog alloc] initWithDirectory:self.reportCaseDirectory];
    log.application = self.fixture;
    PGExecutionPolicy *policy = [[PGExecutionPolicy alloc] initWithAllowsRestart:NO];
    PGExecutionReceipt *denied = nil;
    PGOperateResult result = [PGOperatePlayer traceOperate:operate nodes:source.nodes inApp:self.fixture cases:nil log:log
        timeoutMillis:8000 resolveElement:YES screen:source.frame.size policy:policy receipt:&denied];
    XCTAssertTrue(log.triggered && log.backgroundObserved);
    XCTAssertEqual(result,PGOperateResultSkipped);
    XCTAssertFalse(denied.injectionAttempted);
    XCTAssertEqual(self.injection.attempts,0u);
    XCUIApplicationState backgroundState = self.fixture.state;
    XCTAssertTrue(backgroundState == XCUIApplicationStateRunningBackground || backgroundState == XCUIApplicationStateRunningBackgroundSuspended);
    [self attachJSON:@{@"result":@(result),@"injection_attempted":@(denied.injectionAttempted),@"coordinate_injections":@(self.injection.attempts),@"final_state":@(backgroundState),@"execution_id":denied.executionID} name:@"background-denial"];

    [self.fixture activate]; // Explicit test cleanup/positive control, not replay of the denied plan.
    XCTAssertTrue([self.fixture waitForState:XCUIApplicationStateRunningForeground timeout:5]);
    PGLiveBindingObservation *fresh = [self capture];
    NSArray<PGElementNode *> *current = PGLiveBindingNodes(fresh.nodes,@"fixture.ordinary.entry",@"Button");
    XCTAssertEqual(current.count,1u);
    PGOperate *positive = [PGOperate clickOnNode:current.firstObject]; positive.actionID = @"diagnostic-handoff-positive";
    PGExecutionReceipt *accepted = nil;
    PGOperateResult positiveResult = [PGOperatePlayer traceOperate:positive nodes:fresh.nodes inApp:self.fixture cases:nil log:log
        timeoutMillis:8000 resolveElement:YES screen:fresh.frame.size policy:policy receipt:&accepted];
    XCTAssertEqual(positiveResult,PGOperateResultSuccess);
    XCTAssertTrue(accepted.injectionAttempted);
    XCTAssertEqual(self.injection.attempts,1u);
    XCTAssertNotEqualObjects(denied.executionID,accepted.executionID);
    [log finish];
    [self attachJSON:@{@"passed":@YES,@"negative_injections":@0,@"positive_injections":@(self.injection.attempts),@"negative_execution_id":denied.executionID,@"positive_execution_id":accepted.executionID} name:@"summary"];
    self.caseEvidence[@"passed"] = @YES;
}

- (void)testClippedStubControlsBindInsideSourceClip
{
    XCTSkipIf(![NSProcessInfo.processInfo.environment[@"PEREGRINE_GEOMETRY_FIXTURE"] isEqual:@"1"], @"Requires the standalone clipped geometry fixture linked to the production Stub.");
    XCUIElement *marker = self.fixture.staticTexts[@"geometry.fixture.contract"];
    XCTAssertTrue([marker waitForExistenceWithTimeout:5]);
    id value = marker.value;
    XCTAssertTrue([value isKindOfClass:NSString.class]);
    NSData *data = [[NSData alloc] initWithBase64EncodedString:value options:0];
    NSError *error = nil;
    NSDictionary *contract = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:&error] : nil;
    [self attachJSON:contract ?: @{} name:@"actual-stub-contract"];
    XCTAssertNil(error);
    XCTAssertEqualObjects(contract[@"version"], @1);
    XCTAssertEqualObjects(contract[@"producer"], @"PGStub.elementNodeForView:clip:interactionAllowed:");
    NSArray<PGElementNode *> *nodes = [PGElementNode nodesFromResult:contract[@"source_tree"]];
    XCTAssertEqual(nodes.count,4u);
    PGElementNode *fractionalParent = nodes.firstObject;
    XCTAssertEqualObjects(fractionalParent.geometry.frame, (@[@60.25,@200.25,@60.5,@50.5]));
    XCTAssertEqual(fractionalParent.rect.width,61);
    XCTAssertEqual(fractionalParent.rect.height,51);
    PGEventLog *log = [[PGEventLog alloc] initWithDirectory:self.reportCaseDirectory];
    [log enableObservationTrace];
    PGExecutionPolicy *policy = [[PGExecutionPolicy alloc] initWithAllowsRestart:NO];
    NSMutableArray *attempts = [NSMutableArray array]; self.caseEvidence[@"geometry_attempts"] = attempts;
    PGCaseSchedule *cases = [[PGCaseSchedule alloc] initWithCases:@[@{@"timeout":@120}]];
    for(NSString *identifier in @[@"geometry.left", @"geometry.right", @"geometry.top", @"geometry.bottom"])
    {
        NSArray *matches = PGLiveBindingNodes(nodes,identifier,nil);
        XCTAssertEqual(matches.count,1u);
        PGElementNode *node = matches.firstObject;
        XCTAssertNotNil(node.geometry);
        XCTAssertTrue([node.geometry matchesRect:node.rect]);
        if([identifier isEqual:@"geometry.left"])
            XCTAssertEqualObjects(node.geometry.clip, (@[@60.25,@200.25,@60.5,@50.5]));
        NSArray *expected = contract[@"expected_rects"][identifier];
        XCTAssertEqual(expected.count,4u);
        XCTAssertEqualObjects(expected, (@[@(node.rect.left),@(node.rect.top),@(node.rect.width),@(node.rect.height)]));
        NSError *snapshotError = nil;
        id<XCUIElementSnapshot> actual = [self.fixture.buttons[identifier] snapshotWithError:&snapshotError];
        XCTAssertNil(snapshotError);
        XCTAssertNotNil(actual);
        PGOperate *operate = [PGOperate clickOnNode:node]; operate.actionID = identifier;
        PGExecutionReceipt *receipt = nil;
        PGOperateResult result = [PGOperatePlayer traceOperate:operate nodes:nodes inApp:self.fixture cases:cases log:log
            timeoutMillis:8000 resolveElement:YES screen:self.fixture.frame.size policy:policy receipt:&receipt];
        NSArray *point = self.injection.points.lastObject ?: @[];
        [attempts addObject:@{@"identifier":identifier,@"source_frame":node.geometry.frame,@"source_clip":node.geometry.clip,
            @"action_rect":expected,@"public_snapshot_frame":PGLiveBindingRect(actual.frame),@"result":@(result),
            @"injection_attempted":@(receipt.injectionAttempted),@"point":point,@"execution_id":receipt.executionID}];
        XCTAssertEqual(result,PGOperateResultSuccess);
        XCTAssertEqual(cases.failCount,0);
        XCTAssertTrue(receipt.injectionAttempted);
        XCTAssertEqual(self.injection.attempts,attempts.count);
        XCTAssertEqual(point.count,2u);
        CGRect shown = CGRectMake([expected[0] doubleValue],[expected[1] doubleValue],[expected[2] doubleValue],[expected[3] doubleValue]);
        CGPoint injected = CGPointMake([point[0] doubleValue],[point[1] doubleValue]);
        XCTAssertTrue(CGRectContainsPoint(shown,injected));
        NSArray *clip = node.geometry.clip, *frame = node.geometry.frame;
        XCTAssertTrue(CGRectContainsPoint(CGRectMake([clip[0] doubleValue],[clip[1] doubleValue],[clip[2] doubleValue],[clip[3] doubleValue]),injected));
        XCTAssertTrue(CGRectContainsPoint(CGRectMake([frame[0] doubleValue],[frame[1] doubleValue],[frame[2] doubleValue],[frame[3] doubleValue]),injected));
    }
    [log finish];
    [log.observationTrace finishAt:[log currentUptime]];
    [self attachJSON:@{@"passed":@YES,@"actual_coordinate_injections":@(self.injection.attempts),@"attempts":attempts} name:@"summary"];
    self.caseEvidence[@"passed"] = @YES;
}

// These markers are target-authored atomic facts, not predicted Player results.
- (NSDictionary *)hitFixtureJSON:(NSString *)identifier
{
    XCUIElement *marker = self.fixture.staticTexts[identifier];
    XCTAssertTrue([marker waitForExistenceWithTimeout:5]);
    id value = marker.value;
    XCTAssertTrue([value isKindOfClass:NSString.class]);
    NSData *data = [[NSData alloc] initWithBase64EncodedString:value options:0];
    XCTAssertNotNil(data);
    NSError *error = nil;
    id decoded = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:&error] : nil;
    XCTAssertNil(error);
    XCTAssertTrue([decoded isKindOfClass:NSDictionary.class]);
    return decoded;
}

- (NSDictionary *)hitFixtureContractCheckingSource:(BOOL)checkSource
{
    NSDictionary *contract = [self hitFixtureJSON:@"hit.fixture.contract"];
    [self attachJSON:contract name:@"actual-stub-contract"];
    XCTAssertEqualObjects(contract[@"version"], @1);
    XCTAssertEqualObjects(contract[@"producer"], @"PGStub.elementNodeForView:clip:interactionAllowed:");
    NSArray *ids = @[@"hit.primary", @"hit.intercepted", @"hit.clipped_cover", @"hit.outside_parent"];
    XCTAssertEqualObjects([contract[@"expected_reachable"] allKeys].count ?
        [[contract[@"expected_reachable"] allKeys] sortedArrayUsingSelector:@selector(compare:)] : @[],
        [ids sortedArrayUsingSelector:@selector(compare:)]);
    // Ground truth must still be collected when source routing is wrong. Its
    // direct touches are checked against independent UIKit activation facts.
    if(!checkSource) return contract;
    NSArray<PGElementNode *> *nodes = [PGElementNode nodesFromResult:contract[@"source_tree"]];
    XCTAssertEqual(nodes.count,1u);
    for(NSString *identifier in ids)
    {
        NSArray *matches = PGLiveBindingNodes(nodes,identifier,nil);
        XCTAssertEqual(matches.count,1u);
        PGElementNode *node = matches.firstObject;
        XCTAssertNotNil(node.geometry);
        XCTAssertNotNil(node.hitTest);
        XCTAssertTrue([node.hitTest matchesGeometry:node.geometry]);
        XCTAssertEqualObjects(@(node.hitTest.reachable),contract[@"expected_reachable"][identifier]);
        XCTAssertEqualObjects(contract[@"expected_rects"][identifier],
            (@[@(node.rect.left),@(node.rect.top),@(node.rect.width),@(node.rect.height)]));
        XCTAssertTrue([PGActionFilter includeNode:node kind:PGActionFilterSceneEvidence visits:0]);
        XCTAssertEqual([PGActionFilter includeNode:node kind:PGActionFilterEnabled visits:0],node.hitTest.reachable);
    }
    return contract;
}

- (void)testObservationSourceDiagnosticsMatchCapture
{
    // One launch, two real production captures, no Player, selector or gesture.
    // The startup contract predates RPC metadata and need not declare a probe.
    XCTAssertGreaterThan(self.reportCaseDirectory.length, 0u, @"A unique evidence directory is required.");
    NSDictionary *contract = [self hitFixtureContractCheckingSource:NO];
    NSDictionary *initial = [self hitFixtureJSON:@"hit.fixture.facts"];
    [self attachJSON:initial name:@"initial-target-facts"];
    [self attachJSON:initial[@"provider"] name:@"actual-provider"];
    NSDictionary *zeroActivations = @{@"hit.primary":@0, @"hit.intercepted":@0,
                                      @"hit.clipped_cover":@0, @"hit.outside_parent":@0};
    XCTAssertEqualObjects(initial[@"contract"], contract);
    XCTAssertEqualObjects(initial[@"activations"], zeroActivations);
    for(NSString *key in @[@"total_touches", @"interceptor_count", @"trap_count"])
        XCTAssertEqualObjects(initial[key], @0);

    PGEventLog *log = [[PGEventLog alloc] initWithDirectory:self.reportCaseDirectory];
    [log enableObservationTrace];
    PGStubClient *client = [PGStubClient new];
    NSMutableArray<PGStepScreen *> *screens = [NSMutableArray array];
    NSMutableArray<NSDictionary *> *captures = [NSMutableArray array];
    __block NSDictionary *selection = nil;
    __block NSDictionary *probe = nil;
    NSArray<NSString *> *probeFields = @[@"version", @"scope", @"requests", @"attempts", @"hit_test_calls",
                                       @"target", @"blocked", @"unknown", @"unknown_reasons"];
    NSMutableDictionary *expectedProbe = [NSMutableDictionary dictionary];
    @try
    {
        PGStubWatch *watch = [[PGStubWatch alloc] initWithClient:client port:11371
            bundleID:NSProcessInfo.processInfo.environment[@"PEREGRINE_BINDING_FIXTURE_BUNDLE_ID"]];
        BOOL alive = [watch probeAtLaunch]; // Production ping and app_info ownership RPC.
        selection = watch.diagnostics;
        [log recordEventType:@"source_selection" fields:selection];
        [self attachJSON:selection name:@"actual-source-selection"];
        XCTAssertTrue(alive);
        XCTAssertEqualObjects(selection[@"selection_reason"], @"verified");
        XCTAssertEqualObjects(selection[@"stub_alive"], @YES);
        XCTAssertEqualObjects(selection[@"port_enabled"], @YES);
        NSDictionary *capabilities = selection[@"capabilities"];
        XCTAssertEqualObjects(capabilities[@"hit_test_version"], @1);
        XCTAssertEqualObjects(capabilities[@"diagnostics_version"], @1);
        [self attachJSON:@{@"provider":initial[@"provider"], @"capabilities":capabilities}
                    name:@"actual-provider-capabilities"];

        for(NSNumber *useStub in @[@YES, @NO])
        {
            PGStepScreen *screen = [PGStepScreen new];
            screen.eventLog = log;
            NSTimeInterval started = NSProcessInfo.processInfo.systemUptime;
            [screen captureInApplication:self.fixture stubAlive:useStub.boolValue client:client
                port:useStub.boolValue ? 11371 : 0 snapshotMode:!useStub.boolValue
                correctClicks:NO segmentation:[PGSegmentation new]];
            double elapsed = (NSProcessInfo.processInfo.systemUptime - started) * 1000.0;
            XCTAssertGreaterThan(screen.nodes.count, 0u);
            XCTAssertGreaterThan(screen.observationID.length, 0u);
            XCTAssertEqualObjects(screen.source, useStub.boolValue ? @"stub" : @"snapshot");
            XCTAssertFalse(screen.hierarchyUnread);
            NSDictionary *counts = [PGHitTestEvidence countsInNodes:screen.nodes];
            NSDictionary *visibility=[PGVisibilityEvidence countsInNodes:screen.nodes];
            XCTAssertEqualObjects(visibility[@"invalid"],@0);
            XCTAssertGreaterThan([visibility[@"unknown"] integerValue],0);
            for(PGElementNode *node in [PGElementNode flattenedNodes:screen.nodes])
            {
                XCTAssertTrue(node.visibility.isValid);
                if(useStub.boolValue) XCTAssertEqualObjects(node.visibility.basis,@"uikit_hierarchy");
                else XCTAssertTrue(([@[@"public_snapshot",@"pixels"] containsObject:node.visibility.basis]));
                if(!useStub.boolValue) XCTAssertFalse(node.visibility.knownAbsent);
            }
            [screens addObject:screen];
            [captures addObject:@{@"observation_id":screen.observationID, @"source":screen.source,
                @"nodes_count":@([PGElementNode flattenedNodes:screen.nodes].count),
                @"point_nodes":counts, @"visibility_nodes":visibility, @"elapsed_ms":@(elapsed)}];
            [self attachJSON:PGLiveBindingNodeFields(screen.nodes)
                        name:useStub.boolValue ? @"stub-captured-nodes" : @"snapshot-captured-nodes"];
            if(useStub.boolValue)
            {
                XCTAssertTrue([screen.rawTree isKindOfClass:NSArray.class]);
                XCTAssertGreaterThan(screen.rawTree.count, 0u);
                [self attachJSON:screen.rawTree name:@"rpc-stub-tree"];
                id root = screen.rawTree.firstObject;
                XCTAssertTrue([root isKindOfClass:NSDictionary.class]);
                probe = root[@"source_diagnostics"];
                XCTAssertTrue([probe isKindOfClass:NSDictionary.class]);
                [self attachJSON:probe name:@"rpc-source-diagnostics"];
                // RPC extensions (currently limit) are not standardized fields.
                // Retain the untouched raw attachment, compare only this contract.
                for(NSString *key in probeFields)
                {
                    XCTAssertNotNil(probe[key], @"Missing required RPC probe field %@", key);
                    expectedProbe[key] = probe[key];
                }
                [self attachJSON:expectedProbe name:@"expected-source-probe-fields"];
                XCTAssertEqualObjects(probe[@"version"], @1);
                XCTAssertEqualObjects(probe[@"scope"], @"eligible_probe_requests");
                for(NSString *key in @[@"requests", @"attempts", @"hit_test_calls", @"target", @"blocked"])
                    XCTAssertGreaterThan([probe[key] integerValue], 0);
                XCTAssertGreaterThan([counts[@"target"] integerValue], 0);
                XCTAssertGreaterThan([counts[@"blocked"] integerValue], 0);
            }
            else
            {
                XCTAssertNil(screen.rawTree);
                XCTAssertNotNil(screen.capturedSnapshot);
                XCTAssertGreaterThan([counts[@"unknown"] integerValue], 0);
                XCTAssertEqualObjects(counts[@"target"], @0);
                XCTAssertEqualObjects(counts[@"blocked"], @0);
            }
        }
        XCTAssertNotEqualObjects(screens[0].observationID, screens[1].observationID);
        NSDictionary *final = [self hitFixtureJSON:@"hit.fixture.facts"];
        [self attachJSON:final name:@"actual-target-facts"];
        [self attachJSON:captures name:@"actual-captures"];
        XCTAssertEqualObjects(final, initial, @"Read-only captures must preserve target-authored atomic facts.");
        XCTAssertEqualObjects(final[@"activations"], zeroActivations);
        for(NSString *key in @[@"total_touches", @"interceptor_count", @"trap_count"])
            XCTAssertEqualObjects(final[key], @0);
        XCTAssertEqual(self.injection.attempts, 0u);
        XCTAssertEqual(self.injection.points.count, 0u);
        [log recordEventType:@"task_end" fields:@{@"scope":@"read_only_source_capture_fixture",
            @"captures":@2, @"actions":@0}];
    }
    @finally
    {
        // A complete footer and synchronized event file are required even when
        // an assertion aborts; failed cases retain passed=false in tearDown.
        [log.observationTrace finishAt:[log currentUptime]];
        [log finish];
    }
    XCTAssertTrue(log.observationTrace.complete);
    NSError *error = nil;
    NSString *text = [NSString stringWithContentsOfFile:log.filePath encoding:NSUTF8StringEncoding error:&error];
    XCTAssertNotNil(text); XCTAssertNil(error);
    NSMutableArray<NSDictionary *> *events = [NSMutableArray array];
    for(NSString *line in [text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet])
    {
        if(line.length == 0) continue;
        id event = [NSJSONSerialization JSONObjectWithData:[line dataUsingEncoding:NSUTF8StringEncoding] options:0 error:&error];
        XCTAssertNil(error); XCTAssertTrue([event isKindOfClass:NSDictionary.class]);
        [events addObject:event];
    }
    NSArray *sourceEvents = [events filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"event_type == %@", @"observation_source"]];
    NSArray *readableEvents = [events filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"event_type == %@", @"observation_hit_test"]];
    NSArray *selections = [events filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"event_type == %@", @"source_selection"]];
    XCTAssertEqual(sourceEvents.count, 2u); XCTAssertEqual(readableEvents.count, 2u); XCTAssertEqual(selections.count, 1u);
    for(NSString *key in selection) XCTAssertEqualObjects(selections[0][key], selection[key]);
    for(NSUInteger index = 0; index < 2; index++)
    {
        NSDictionary *event = sourceEvents[index], *readable = readableEvents[index], *capture = captures[index];
        XCTAssertEqualObjects(event[@"diagnostics_version"], @1);
        XCTAssertEqualObjects(event[@"stage"], @"capture_end");
        XCTAssertEqualObjects(event[@"source"], capture[@"source"]);
        XCTAssertEqualObjects(event[@"read_status"], @"available");
        XCTAssertEqualObjects(event[@"observation_id"], capture[@"observation_id"]);
        XCTAssertEqualObjects(event[@"attempted_source"], capture[@"source"]);
        XCTAssertEqualObjects(event[@"hierarchy_status"], index == 0 ? @"not_attempted" : @"available");
        XCTAssertEqualObjects(event[@"nodes_reused"], @NO);
        XCTAssertEqualObjects(event[@"node_origin_observation_id"], capture[@"observation_id"]);
        XCTAssertEqualObjects(event[@"point_nodes"], capture[@"point_nodes"]);
        XCTAssertEqualObjects(event[@"visibility_nodes"],capture[@"visibility_nodes"]);
        XCTAssertEqualObjects(readable[@"observation_id"], capture[@"observation_id"]);
        XCTAssertEqualObjects(readable[@"source"], capture[@"source"]);
        XCTAssertEqualObjects(readable[@"readable"], @YES);
        XCTAssertEqualObjects(readable[@"counts"], capture[@"point_nodes"]);
        id duration = event[@"duration_ms"];
        XCTAssertTrue([duration isKindOfClass:NSNumber.class]);
        XCTAssertTrue(isfinite([duration doubleValue]));
        XCTAssertGreaterThanOrEqual([duration doubleValue], 0.0);
        XCTAssertLessThan([duration doubleValue], 30000.0);
        XCTAssertLessThanOrEqual([duration doubleValue], [capture[@"elapsed_ms"] doubleValue] + 100.0);
        XCTAssertEqualObjects(event[@"source_probe_status"], index == 0 ? @"valid" : @"not_applicable");
        if(index == 0)
        {
            NSDictionary *loggedProbe = event[@"source_probe"];
            XCTAssertTrue([loggedProbe isKindOfClass:NSDictionary.class]);
            XCTAssertEqualObjects([loggedProbe dictionaryWithValuesForKeys:probeFields], expectedProbe);
        }
        else XCTAssertNil(event[@"source_probe"]);
        [self attachJSON:event name:index == 0 ? @"stub-source-fields" : @"snapshot-source-fields"];
    }
    self.caseEvidence[@"scope"] = @"read_only_production_capture_sources";
    self.caseEvidence[@"captures"] = captures;
    self.caseEvidence[@"action_inputs"] = @0;
    self.caseEvidence[@"gate_inputs"] = @0;
    self.caseEvidence[@"passed"] = @YES;
}

- (void)testMalformedTreeQuarantineAndFreshCaptureRecovery
{
    XCTAssertGreaterThan(self.reportCaseDirectory.length,0u);
    [self hitFixtureContractCheckingSource:NO];
    NSDictionary *initial=[self hitFixtureJSON:@"hit.fixture.facts"];
    [self attachJSON:initial name:@"initial-target-facts"];
    PGEventLog *log=[[PGEventLog alloc] initWithDirectory:self.reportCaseDirectory];[log enableObservationTrace];
    PGIntegrityFaultClient *client=[PGIntegrityFaultClient new];
    PGExecutionPolicy *policy=[[PGExecutionPolicy alloc] initWithAllowsRestart:NO];
    PGStepScreen *screen=[PGStepScreen new];screen.eventLog=log;
    NSMutableArray *attempts=[NSMutableArray new];
    @try
    {
        [log recordEventType:@"task_start" fields:@{@"result":@"com.peregrine.SourceDiagnosticsFixture",@"allows_restart":@NO,
            @"scope":@"faulted_transport_then_real_capture_recovery"}];
        PGStubWatch *watch=[[PGStubWatch alloc] initWithClient:client port:11371
            bundleID:NSProcessInfo.processInfo.environment[@"PEREGRINE_BINDING_FIXTURE_BUNDLE_ID"]];
        XCTAssertTrue([watch probeAtLaunch]);[log recordEventType:@"source_selection" fields:watch.diagnostics];
        client.fault=@"control";
        PGStepScreen *control=[PGStepScreen new];
        [control captureInApplication:self.fixture stubAlive:YES client:client port:11371 snapshotMode:NO correctClicks:NO segmentation:nil];
        XCTAssertTrue(control.treeIntegrity.isValid);
        XCTAssertNotEqual([[PGOverlayGate new] decisionForScreen:control application:self.fixture].action,PGOverlayActionNone);
        for(NSString *fault in @[@"visibility",@"geometry",@"hit_test",@"children",@"unreceived"])
        {
            client.fault=fault;
            [screen captureInApplication:self.fixture stubAlive:YES client:client port:11371 snapshotMode:NO correctClicks:NO segmentation:nil];
            [policy observeTreeIntegrity:screen.treeIntegrity];[policy beginStep];
            XCTAssertFalse([PGObservationAdmission admitScreen:screen policy:policy]);
            if([fault isEqual:@"unreceived"]) XCTAssertNil(screen.treeIntegrity);
            else
            {
                XCTAssertEqual(screen.nodes.count,1u);XCTAssertFalse(screen.treeIntegrity.isValid);
                XCTAssertEqualObjects(screen.treeIntegrity.fields[@"reasons"],(@{fault:@1}));
                XCTAssertTrue(screen.hierarchyUnread);XCTAssertFalse(screen.usePoints);
                [self attachJSON:client.receivedTree name:[fault stringByAppendingString:@"-received-rpc"]];
                [self attachJSON:client.faultTree name:[fault stringByAppendingString:@"-fault-wire"]];
            }
            PGOperate *op=[PGOperate new];op.act=@"CLICK_TEXT";op.queryText=@"Primary";op.actionID=fault;
            PGExecutionReceipt *receipt=nil;
            PGOperateResult result=[PGOperatePlayer traceOperate:op nodes:screen.nodes inApp:self.fixture cases:nil log:log
                timeoutMillis:8000 resolveElement:YES screen:self.fixture.frame.size policy:policy receipt:&receipt];
            XCTAssertEqual(result,PGOperateResultSkipped);XCTAssertFalse(receipt.injectionAttempted);
            XCTAssertEqual(self.injection.attempts,0u);
            [attempts addObject:@{@"fault":fault,@"result":@(result),@"injection_attempted":@(receipt.injectionAttempted),
                @"integrity":screen.treeIntegrity.fields ?: (id)NSNull.null,@"observation_id":screen.observationID,
                @"execution_id":receipt.executionID}];
        }
        NSDictionary *deniedFacts=[self hitFixtureJSON:@"hit.fixture.facts"];
        [self attachJSON:deniedFacts name:@"after-denial-target-facts"];
        XCTAssertEqualObjects(deniedFacts,initial);
        client.fault=nil;
        [screen captureInApplication:self.fixture stubAlive:YES client:client port:11371 snapshotMode:NO correctClicks:NO segmentation:nil];
        XCTAssertTrue(screen.treeIntegrity.isValid);XCTAssertTrue([PGObservationAdmission admitScreen:screen policy:policy]);
        PGOverlayDecision *ordinary=[PGOverlayDecision new];[policy observeDecision:ordinary scene:@"ordinary"];
        NSArray *matches=PGLiveBindingNodes(screen.nodes,@"hit.primary",nil);XCTAssertEqual(matches.count,1u);
        PGOperate *op=[PGOperate clickOnNode:matches.firstObject];op.actionID=@"fresh-valid-positive";
        PGExecutionReceipt *receipt=nil;
        PGOperateResult result=[PGOperatePlayer traceOperate:op nodes:screen.nodes inApp:self.fixture cases:nil log:log
            timeoutMillis:8000 resolveElement:YES screen:self.fixture.frame.size policy:policy receipt:&receipt];
        XCTAssertEqual(result,PGOperateResultSuccess);XCTAssertTrue(receipt.injectionAttempted);
        XCTAssertEqual(self.injection.attempts,1u);
        NSDictionary *final=[self hitFixtureJSON:@"hit.fixture.facts"];[self attachJSON:final name:@"actual-target-facts"];
        XCTAssertEqualObjects(final[@"activations"][@"hit.primary"],@1);
        XCTAssertEqualObjects(final[@"total_touches"],@1);XCTAssertEqualObjects(final[@"trap_count"],@0);
        [attempts addObject:@{@"fault":@"fresh-valid",@"result":@(result),@"injection_attempted":@(receipt.injectionAttempted),
            @"integrity":screen.treeIntegrity.fields,@"observation_id":screen.observationID,@"execution_id":receipt.executionID}];
        [self attachJSON:attempts name:@"integrity-attempts"];
        [log recordEventType:@"task_end" fields:@{@"scope":@"faulted_transport_then_real_capture_recovery",@"attempts":@(attempts.count)}];
    }
    @finally { [log.observationTrace finishAt:[log currentUptime]];[log finish]; }
    XCTAssertTrue(log.observationTrace.complete);
    self.caseEvidence[@"scope"]=@"faulted_transport_real_parser_admission_player_and_uikit_positive";
    self.caseEvidence[@"attempts"]=attempts;self.caseEvidence[@"passed"]=@YES;
}

- (void)testSourcePointEvidenceControlsAdmission
{
    XCTSkipIf(![NSProcessInfo.processInfo.environment[@"PEREGRINE_HIT_TEST_FIXTURE"] isEqual:@"1"], @"Requires the standalone real UIKit/Stub fixture.");
    NSDictionary *contract = [self hitFixtureContractCheckingSource:YES];
    NSDictionary *initial = [self hitFixtureJSON:@"hit.fixture.facts"];
    XCTAssertEqualObjects(initial[@"total_touches"],@0);
    NSArray<PGElementNode *> *nodes = [PGElementNode nodesFromResult:contract[@"source_tree"]];
    PGEventLog *log = [[PGEventLog alloc] initWithDirectory:self.reportCaseDirectory];
    [log enableObservationTrace];
    PGExecutionPolicy *policy = [[PGExecutionPolicy alloc] initWithAllowsRestart:NO];
    PGCaseSchedule *cases = [[PGCaseSchedule alloc] initWithCases:@[@{@"timeout":@120}]];
    NSMutableArray *attempts = [NSMutableArray array]; self.caseEvidence[@"hit_attempts"] = attempts;
    NSUInteger expectedInjections = 0;
    for(NSString *identifier in @[@"hit.primary", @"hit.intercepted", @"hit.clipped_cover", @"hit.outside_parent"])
    {
        PGElementNode *node = PGLiveBindingNodes(nodes,identifier,nil).firstObject;
        BOOL allowed = node.hitTest.reachable;
        PGOperate *operate = [PGOperate clickOnNode:node]; operate.actionID = identifier;
        NSUInteger before = self.injection.attempts;
        PGExecutionReceipt *receipt = nil;
        PGOperateResult result = [PGOperatePlayer traceOperate:operate nodes:nodes inApp:self.fixture cases:cases log:log
            timeoutMillis:8000 resolveElement:YES screen:self.fixture.frame.size policy:policy receipt:&receipt];
        if(allowed) expectedInjections++;
        [attempts addObject:@{@"identifier":identifier,@"source_hit_test":node.hitTest.fields,
            @"result":@(result),@"injection_attempted":@(receipt.injectionAttempted),
            @"injections_before":@(before),@"injections_after":@(self.injection.attempts),@"execution_id":receipt.executionID}];
        XCTAssertEqual(result,allowed ? PGOperateResultSuccess : PGOperateResultSkipped);
        XCTAssertNotNil(receipt);
        XCTAssertEqual(receipt.injectionAttempted,allowed);
        XCTAssertEqual(self.injection.attempts,expectedInjections);
        XCTAssertEqual(cases.failCount,0);
    }
    [log finish];
    [log.observationTrace finishAt:[log currentUptime]];
    NSDictionary *facts = [self hitFixtureJSON:@"hit.fixture.facts"];
    [self attachJSON:facts name:@"actual-target-facts"];
    XCTAssertEqualObjects(facts[@"contract"],contract);
    XCTAssertEqualObjects(facts[@"activations"], (@{@"hit.primary":@1,@"hit.intercepted":@0,@"hit.clipped_cover":@1,@"hit.outside_parent":@0}));
    XCTAssertEqualObjects(facts[@"total_touches"],@2);
    XCTAssertEqualObjects(facts[@"interceptor_count"],@0);
    XCTAssertEqualObjects(facts[@"trap_count"],@0);
    XCTAssertEqual(self.injection.attempts,2u);
    self.caseEvidence[@"passed"] = @YES;
}

- (void)testInputReadinessUsesBoundedKeyboardWait
{
    NSMutableArray *results = [NSMutableArray array];
    for(NSString *mode in @[@"numeric", @"readonly", @"changed"])
    {
        [self.fixture terminate];
        self.fixture.launchEnvironment = @{@"INPUT_FIXTURE_MODE": mode};
        [self.fixture launch];
        self.fixture.inputSnapshots = [NSMutableArray array];
        self.fixture.inputSnapshotObjects = [NSMutableArray array];
        BOOL outside = NO;
        NSArray *nodes = [PGSnapshotTree nodesFromApplication:self.fixture pageName:NULL outsideApp:&outside];
        XCTAssertFalse(outside);
        PGElementNode *field = nil;
        for(PGElementNode *node in nodes)
            if([node.identifier isEqual:@"input.field"]) { XCTAssertNil(field); field = node; }
        XCTAssertNotNil(field);
        XCTAssertFalse(self.fixture.keyboards.firstMatch.exists);
        PGOperate *operate = [PGOperate clickOnNode:field];
        operate.act = @"TYPE"; operate.text = @"42";
        NSString *directory = [self.reportCaseDirectory stringByAppendingPathComponent:mode];
        PGEventLog *log = [[PGEventLog alloc] initWithDirectory:directory];
        [log enableObservationTrace];
        [log recordEventType:@"task_start" fields:@{@"result": @"com.peregrine.InputReadinessFixture", @"allows_restart": @NO,
            @"execution_policy_version": @1, @"scope": @"actual_uikit_input_readiness"}];
        PGExecutionReceipt *receipt = nil;
        PGOperateResult result = [PGOperatePlayer traceOperate:operate nodes:nodes inApp:self.fixture cases:nil log:log
            timeoutMillis:8000 resolveElement:NO screen:self.fixture.frame.size policy:[[PGExecutionPolicy alloc] initWithAllowsRestart:NO] receipt:&receipt];
        [log recordEventType:@"task_end" fields:@{@"result": @"finished"}];
        [log finish]; [log.observationTrace finishAt:[log currentUptime]];
        [self attachJSON:self.fixture.inputSnapshots name:[mode stringByAppendingString:@"-raw-source-reads"]];
        NSMutableArray *converted = [NSMutableArray array];
        for(id<XCUIElementSnapshot> snapshot in self.fixture.inputSnapshotObjects)
        {
            PGLiveRetainedSnapshot *readback = [PGLiveRetainedSnapshot new]; readback.snapshot = snapshot;
            NSArray *reconverted = [PGSnapshotTree nodesFromApplication:(XCUIApplication *)readback pageName:NULL outsideApp:NULL];
            NSMutableArray *inputFields = [NSMutableArray array];
            for(PGElementNode *node in [PGElementNode flattenedNodes:reconverted])
                [inputFields addObject:@{@"type":node.type ?: @"", @"identifier":node.identifier ?: @"", @"label":node.label ?: @"",
                    @"value":node.value ?: @"", @"enabled":node.enabled ?: NSNull.null,
                    @"rect":@[@(node.rect.left),@(node.rect.top),@(node.rect.width),@(node.rect.height)],
                    @"visible":@(node.visible),@"clickable":@(node.clickable),@"interactive":@(node.interactive),
                    @"scrollable":@(node.scrollable),@"sheet":@(node.sheet)}];
            [converted addObject:@{@"read_index":@(converted.count),
                @"snapshot_identity":[NSString stringWithFormat:@"%p", (__bridge void *)snapshot], @"nodes":inputFields}];
        }
        [self attachJSON:converted name:[mode stringByAppendingString:@"-normalized-retained-reads"]];
        self.fixture.inputSnapshots = nil;
        self.fixture.inputSnapshotObjects = nil;
        NSString *lines = [NSString stringWithContentsOfFile:log.filePath encoding:NSUTF8StringEncoding error:NULL];
        NSMutableArray *readiness = [NSMutableArray array];
        for(NSString *line in [lines componentsSeparatedByString:@"\n"])
        {
            NSDictionary *event = [NSJSONSerialization JSONObjectWithData:[line dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL];
            if([event[@"event_type"] isEqual:@"input_readiness"]) [readiness addObject:event];
        }
        XCTAssertEqual(readiness.count, 1u);
        NSDictionary *ready = readiness.firstObject;
        XCTAssertEqualObjects(ready[@"execution_id"], receipt.executionID);
        XCTAssertTrue(receipt.injectionAttempted); // Only the one preceding focus tap is guaranteed here.
        NSString *value = [self.fixture descendantsMatchingType:XCUIElementTypeTextView].firstMatch.value;
        if([mode isEqual:@"numeric"])
        {
            XCTAssertEqual(result, PGOperateResultSuccess);
            XCTAssertEqualObjects(ready[@"reason"], @"ready_after_wait");
            XCTAssertGreaterThan([ready[@"attempts"] integerValue], 0);
            XCTAssertEqualObjects(value, @"42");
        }
        else
        {
            XCTAssertEqual(result, [mode isEqual:@"readonly"] ? PGOperateResultExecutionFailed : PGOperateResultSkipped);
            XCTAssertNotEqualObjects(value, @"42");
            if([mode isEqual:@"readonly"])
                XCTAssertTrue(([@[@"keyboard_unavailable", @"keyboard_wait_budget"] containsObject:ready[@"reason"]]));
            else XCTAssertEqualObjects(ready[@"reason"], @"source_changed");
        }
        [results addObject:@{@"mode": mode, @"result": @(result), @"readiness": ready ?: @{}, @"value": value ?: @"",
            @"execution_id": receipt.executionID ?: @""}];
    }
    [self attachJSON:results name:@"input-results"];
    XCTAssertEqual(self.injection.attempts, 3u);
    self.caseEvidence[@"passed"] = @YES;
}

- (void)testProtectedEntrySurvivesRecoveryVerification
{
    if(self.reportCaseDirectory.length == 0)
        self.reportCaseDirectory = [NSTemporaryDirectory() stringByAppendingPathComponent:[@"verification-feedback-" stringByAppendingString:self.caseID]];
    PGEventLog *log = [[PGEventLog alloc] initWithDirectory:self.reportCaseDirectory];
    [log enableObservationTrace];
    [log recordEventType:@"task_start" fields:@{@"result":@"com.peregrine.VerificationFeedbackFixture", @"allows_restart":@NO,
        @"execution_policy_version":@1, @"exploration_outcome_version":@2, @"recovery_outcome_version":@1,
        @"scope":@"actual_uikit_verification_feedback"}];
    PGModel *model = [PGModel new]; model.skipRestart = YES;
    // Target is a public selector configuration for the deliberate first entry;
    // no target filter remains when checking alternative selection/cooldown.
    model.selector.target = @"verification.open";
    PGExplorationFeedback *feedback = [[PGExplorationFeedback alloc] initWithModel:model log:log];
    PGRecoveryProbe *probe = [[PGRecoveryProbe alloc] initWithLog:log];
    PGStepScreen *screen = [PGStepScreen new]; screen.eventLog = log;
    PGOutsideGate *outside = [PGOutsideGate new]; outside.eventLog = log;
    PGOverlayGate *overlay = [PGOverlayGate new]; overlay.eventLog = log; overlay.allowsRestart = NO;
    PGImageGate *image = [PGImageGate new]; image.eventLog = log;
    PGExecutionPolicy *policy = [[PGExecutionPolicy alloc] initWithAllowsRestart:NO];
    NSMutableArray *reads = [NSMutableArray array], *eligibility = [NSMutableArray array];
    NSMutableSet *observationIDs = [NSMutableSet set];
    NSTimeInterval started = log.currentUptime;
    __block NSTimeInterval previousCapture = 0;
    __block NSUInteger step = 0, verificationHolds = 0;
    __block BOOL completed = NO;
    __block NSInteger entryChoiceCount = 0;
    self.caseEvidence[@"reads"] = reads; self.caseEvidence[@"eligibility"] = eligibility;
    self.caseEvidence[@"scope"] = @"actual_uikit_verification_feedback";
    self.caseEvidence[@"scheme"] = @"none";
    self.caseEvidence[@"facts_file"] = @"Documents/hit-facts.json";

    // No capture, screen, Probe, clock, event or execution override. Every read
    // discards cache, then takes the production public snapshot transport.
    PGOverlayDecision *(^readStep)(NSString *) = ^PGOverlayDecision *(NSString *stage) {
        XCTAssertLessThan(log.currentUptime - started, 30.0, @"Bounded fixture exceeded its time budget");
        [feedback beginStep]; [policy beginStep]; [probe tick];
        [log traceKind:@"step" payload:@{@"component":@"verification_feedback_fixture", @"index":@(step++), @"stage":stage}];
        [screen discardTreeCache];
        [screen captureInApplication:self.fixture stubAlive:NO client:nil port:0 snapshotMode:YES correctClicks:NO segmentation:nil];
        XCTAssertFalse(screen.hierarchyUnread); XCTAssertTrue(screen.hierarchyInspected); XCTAssertTrue(screen.usePoints);
        XCTAssertEqualObjects(screen.source,@"snapshot"); XCTAssertFalse(screen.outside);
        XCTAssertGreaterThan(screen.observationID.length,0u);
        XCTAssertFalse([observationIDs containsObject:screen.observationID]); [observationIDs addObject:screen.observationID];
        XCTAssertGreaterThan(screen.captureStartedAt,previousCapture); previousCapture = screen.captureStartedAt;
        XCTAssertNotNil(screen.capturedSnapshot);
        XCTAssertEqualObjects(screen.capturedSnapshot.sourceObservationID,screen.observationID);
        XCTAssertNil(screen.capturedSnapshot.failure);
        XCTAssertEqual(self.fixture.state,XCUIApplicationStateRunningForeground);
        log.activity = screen.activity;
        [policy observeTreeIntegrity:screen.treeIntegrity];
        PGOverlayDecision *outer = [outside decisionForScreen:screen];
        XCTAssertEqual(outer.action,PGOverlayActionNone);
        PGOverlayDecision *cover = [overlay decisionForScreen:screen application:self.fixture];
        XCTAssertEqual(cover.action,PGOverlayActionNone);
        PGOverlayDecision *decision = [image decisionForScreen:screen application:self.fixture];
        [policy observeDecision:decision scene:@"image"];
        if(decision.action != PGOverlayActionNone)
            [probe observeScreen:screen decision:decision foreground:self.fixture.state == XCUIApplicationStateRunningForeground];
        [feedback observeProtectedDecision:decision];
        if(decision.action == PGOverlayActionNone)
        {
            [probe observeScreen:screen decision:decision foreground:self.fixture.state == XCUIApplicationStateRunningForeground];
            if([probe shouldWaitForVerification])
            {
                verificationHolds++;
                [feedback holdForRecoveryVerificationWithScreen:screen];
                [screen discardTreeCache];
            }
            else [feedback observeScreen:screen];
        }
        NSDictionary *identity = [PGRecoveryIdentity evidenceForScreen:screen salt:self.caseID];
        [reads addObject:@{@"stage":stage, @"index":@(step-1), @"observation_id":screen.observationID,
            @"snapshot_observation_id":screen.capturedSnapshot.sourceObservationID ?: @"",
            @"capture_started_uptime":@(screen.captureStartedAt), @"read_finished_uptime":@(log.currentUptime),
            @"frame":[PGObservationTrace frameForScreen:screen], @"identity":identity,
            @"outside_action":@(outer.action), @"overlay_action":@(cover.action),
            @"image_decision":[PGObservationTrace fieldsForDecision:decision],
            @"awaiting_verification":@(log.recovery.awaitingObservation), @"current_episode":log.recovery.currentEpisode ?: NSNull.null,
            @"last_finished_episode":log.recovery.lastFinishedEpisode ?: NSNull.null,
            @"pending_operate":@([feedback pendingOperate] != nil),
            @"model_observations":@(model.graph.observationCount), @"model_transitions":@(model.graph.transitions.count),
            @"selector_choice_count":@(model.selector.storedStepCount), @"injections":@(self.injection.attempts)}];
        return decision;
    };
    void (^finishStep)(void) = ^{ [feedback finishStep]; [log traceKind:@"step_end" payload:@{}]; };
    PGElementNode *(^uniqueNode)(NSString *) = ^PGElementNode *(NSString *identifier) {
        NSArray *nodes = PGLiveBindingNodes(screen.nodes,identifier,@"Button");
        XCTAssertEqual(nodes.count,1u,@"Expected exactly one actual UIKit button %@",identifier);
        PGElementNode *node = nodes.firstObject;
        XCTAssertTrue(node.visible); XCTAssertTrue(node.enabled.boolValue);
        XCTAssertTrue(node.clickable || node.interactive);
        return node;
    };
    NSArray *(^events)(NSString *, NSString *) = ^NSArray *(NSString *type, NSString *stage) {
        NSError *error = nil;
        NSString *text = [NSString stringWithContentsOfFile:log.filePath encoding:NSUTF8StringEncoding error:&error];
        XCTAssertNotNil(text); XCTAssertNil(error);
        NSMutableArray *matches = [NSMutableArray array];
        for(NSString *line in [text componentsSeparatedByString:@"\n"])
        {
            if(line.length == 0) continue;
            NSDictionary *event = [NSJSONSerialization JSONObjectWithData:[line dataUsingEncoding:NSUTF8StringEncoding] options:0 error:&error];
            XCTAssertNotNil(event); XCTAssertNil(error);
            if([event[@"event_type"] isEqual:type] && (!stage || [event[@"stage"] isEqual:stage])) [matches addObject:event];
        }
        return matches;
    };
    @try
    {
        PGOverlayDecision *initial = readStep(@"initial_home");
        XCTAssertEqual(initial.action,PGOverlayActionNone);
        XCTAssertEqualObjects(screen.activity,@"verification.home");
        XCTAssertTrue(screen.capturedSnapshot.bodyAvailable); XCTAssertEqualObjects(screen.capturedSnapshot.navigationOnly,@NO);
        uniqueNode(@"verification.open"); uniqueNode(@"verification.other");
        NSArray *homeNodes = PGLiveBindingNodeFields(screen.nodes);
        model.selector.space = screen.screenSize;
        PGOperate *open = [model operateForNodes:screen.nodes activity:screen.activity];
        entryChoiceCount = model.selector.storedStepCount;
        XCTAssertEqual(entryChoiceCount,1); // Initial ordinary selection, not an execution/reward counter.
        self.caseEvidence[@"entry_selector_choice_count"] = @(entryChoiceCount);
        XCTAssertEqualObjects(open.act,@"CLICK"); XCTAssertEqualObjects(open.text,@"Open preview");
        XCTAssertEqual([feedback prepareOperate:open screen:screen],PGTargetReadinessWait);
        XCTAssertEqual(feedback.pendingOperate,open);
        finishStep();

        XCTAssertEqual(readStep(@"entry_readiness_fresh_home").action,PGOverlayActionNone);
        XCTAssertEqualObjects(PGLiveBindingNodeFields(screen.nodes),homeNodes);
        XCTAssertEqual(feedback.pendingOperate,open);
        XCTAssertEqual([feedback prepareOperate:open screen:screen],PGTargetReadinessReady);
        XCTAssertTrue(open.exactTarget); XCTAssertEqualObjects(open.queryIdentifier,@"verification.open");
        PGExecutionReceipt *openReceipt = nil;
        PGOperateResult openResult = [PGOperatePlayer traceOperate:open nodes:screen.nodes inApp:self.fixture cases:nil log:log
            timeoutMillis:5000 resolveElement:YES screen:screen.screenSize policy:policy receipt:&openReceipt];
        [feedback noteExecution:open result:openResult screen:screen receipt:openReceipt];
        XCTAssertEqual(openResult,PGOperateResultSuccess); XCTAssertNotNil(openReceipt); XCTAssertTrue(openReceipt.injectionAttempted);
        XCTAssertEqual(openReceipt.finalState,XCUIApplicationStateRunningForeground); XCTAssertEqual(self.injection.attempts,1u);
        self.caseEvidence[@"open_receipt"] = @{@"execution_id":openReceipt.executionID, @"injection_attempted":@(openReceipt.injectionAttempted),
            @"finished_at":@(openReceipt.finishedAt), @"final_state":@(openReceipt.finalState), @"result":@(openResult)};
        model.selector.target = nil;
        finishStep();

        PGOverlayDecision *preview = readStep(@"protected_preview");
        XCTAssertEqual(preview.action,PGOverlayActionOperate); XCTAssertEqualObjects(preview.outcomeScene,@"image_preview");
        XCTAssertEqualObjects(preview.operate.act,@"CLICK"); XCTAssertEqualObjects(preview.operate.text,@"Close");
        XCTAssertNil(feedback.pendingOperate); XCTAssertEqual(model.graph.observationCount,1);
        XCTAssertEqual(model.graph.transitions.count,0u); XCTAssertEqual(model.selector.storedStepCount,entryChoiceCount);
        PGExecutionReceipt *closeReceipt = nil;
        PGOperateResult closeResult = [PGOperatePlayer traceOperate:preview.operate nodes:screen.nodes inApp:self.fixture cases:nil log:log
            timeoutMillis:5000 resolveElement:NO screen:screen.screenSize policy:policy receipt:&closeReceipt];
        [overlay noteDecision:preview succeeded:closeResult == PGOperateResultSuccess];
        [feedback noteProtectedExecution:preview.operate result:closeResult];
        XCTAssertEqual(closeResult,PGOperateResultSuccess); XCTAssertNotNil(closeReceipt); XCTAssertTrue(closeReceipt.injectionAttempted);
        XCTAssertEqual(closeReceipt.finalState,XCUIApplicationStateRunningForeground); XCTAssertEqual(self.injection.attempts,2u);
        XCTAssertTrue(log.recovery.awaitingObservation);
        NSString *episodeID = log.recovery.currentEpisode[@"episode_id"];
        XCTAssertGreaterThan(episodeID.length,0u);
        XCTAssertEqualObjects(log.recovery.currentEpisode[@"trigger"],@"protected_exit");
        XCTAssertEqualObjects(log.recovery.currentEpisode[@"origin_scene"],@"image_preview");
        self.caseEvidence[@"close_receipt"] = @{@"execution_id":closeReceipt.executionID, @"injection_attempted":@(closeReceipt.injectionAttempted),
            @"finished_at":@(closeReceipt.finishedAt), @"final_state":@(closeReceipt.finalState), @"result":@(closeResult)};
        finishStep();

        // ImageGate first retains its own business-return hold; subsequent None
        // decisions enter Probe's independent ordinary verification wait.
        for(NSUInteger attempt = 0; attempt < 6 && log.recovery.active; attempt++)
        {
            [NSThread sleepForTimeInterval:0.3];
            PGOverlayDecision *returnDecision = readStep(@"return_verification");
            XCTAssertEqualObjects(PGLiveBindingNodeFields(screen.nodes),homeNodes,@"Close must return the exact ordinary home");
            if(returnDecision.action != PGOverlayActionNone)
            {
                XCTAssertEqualObjects(returnDecision.outcomeScene,@"image_preview");
                XCTAssertEqual(returnDecision.operate.act.length,0u,@"No second dedicated injection is permitted");
            }
            XCTAssertNil(feedback.pendingOperate); XCTAssertEqual(self.injection.attempts,2u);
            XCTAssertEqual(model.graph.observationCount,1); XCTAssertEqual(model.graph.transitions.count,0u);
            XCTAssertEqual(model.selector.storedStepCount,entryChoiceCount);
            finishStep();
        }
        XCTAssertGreaterThanOrEqual(verificationHolds,1u);
        XCTAssertFalse(log.recovery.active); XCTAssertNil(log.recovery.currentEpisode);
        NSDictionary *finished = log.recovery.lastFinishedEpisode;
        XCTAssertEqualObjects(finished[@"episode_id"],episodeID);
        XCTAssertEqualObjects(finished[@"result"],@"recovered");
        XCTAssertEqualObjects(finished[@"reason"],@"confirmed_observed_exit");
        self.caseEvidence[@"confirmed_episode"] = finished;
        NSArray *ordinary = [events(@"recovery_observation",nil) filteredArrayUsingPredicate:
            [NSPredicate predicateWithBlock:^BOOL(NSDictionary *event, NSDictionary *bindings) {
                return [event[@"scene"] isEqual:@"ordinary"] && [event[@"capture_started_uptime"] doubleValue] > closeReceipt.finishedAt;
            }]];
        XCTAssertGreaterThanOrEqual(ordinary.count,2u);
        XCTAssertGreaterThanOrEqual([ordinary.lastObject[@"capture_started_uptime"] doubleValue] - [ordinary.firstObject[@"capture_started_uptime"] doubleValue],0.5);
        NSString *key = ordinary.firstObject[@"key"];
        XCTAssertGreaterThan(key.length,0u);
        for(NSDictionary *event in ordinary)
        {
            XCTAssertTrue([event[@"fresh"] boolValue]); XCTAssertTrue([event[@"readable"] boolValue]);
            XCTAssertTrue([event[@"foreground"] boolValue]); XCTAssertEqualObjects(event[@"source"],@"snapshot");
            XCTAssertEqualObjects(event[@"key"],key);
        }
        self.caseEvidence[@"ordinary_confirmation_observations"] = ordinary;
        NSArray *returns = events(@"exploration_outcome",@"protected_return");
        XCTAssertEqual(returns.count,1u); XCTAssertEqualObjects(returns.firstObject[@"cooldown_observations"],@8);
        XCTAssertEqualObjects(returns.firstObject[@"execution_id"],openReceipt.executionID);
        XCTAssertEqual(events(@"exploration_outcome",@"observed_progress").count,0u);
        XCTAssertEqual(events(@"exploration_outcome",@"no_progress").count,0u);
        XCTAssertNotNil(model.selector.nodeEligibility);
        XCTAssertFalse(model.selector.nodeEligibility(uniqueNode(@"verification.open")));
        XCTAssertTrue(model.selector.nodeEligibility(uniqueNode(@"verification.other")));
        self.caseEvidence[@"source_entry_cooled"] = @YES;
        self.caseEvidence[@"other_entry_eligible"] = @YES;
        self.caseEvidence[@"cooldown_observations"] = @8;
        self.caseEvidence[@"source_entry_execution_id"] = openReceipt.executionID;
        self.caseEvidence[@"after_confirm_metrics"] = [log.anomalies fields][@"anomalies"];
        XCTAssertEqual(model.selector.storedStepCount,entryChoiceCount);
        self.caseEvidence[@"after_protected_selector_choice_count"] = @(model.selector.storedStepCount);
        // Selection only. A new ordinary action must not be injected or queued.
        PGOperate *other = [model operateForNodes:screen.nodes activity:screen.activity];
        XCTAssertEqualObjects(other.act,@"CLICK"); XCTAssertEqualObjects(other.text,@"Other destination");
        self.caseEvidence[@"selected_other_not_executed"] = [PGObservationTrace fieldsForOperate:other];
        self.caseEvidence[@"after_alternative_selector_choice_count"] = @(model.selector.storedStepCount);
        [model discardLatestOperate];
        XCTAssertNil(feedback.pendingOperate); XCTAssertEqual(model.graph.states.count,1u);
        XCTAssertEqual(model.graph.transitions.count,0u); XCTAssertEqual(model.selector.storedStepCount,entryChoiceCount + 1);

        for(NSUInteger index = 1; index <= 8; index++)
        {
            XCTAssertEqual(readStep(@"cooldown_expiry_read_only").action,PGOverlayActionNone);
            XCTAssertEqualObjects(PGLiveBindingNodeFields(screen.nodes),homeNodes);
            BOOL entryEligible = model.selector.nodeEligibility(uniqueNode(@"verification.open"));
            BOOL otherEligible = model.selector.nodeEligibility(uniqueNode(@"verification.other"));
            [eligibility addObject:@{@"ordinary_reads_since_return":@(index), @"entry_eligible":@(entryEligible),
                @"other_eligible":@(otherEligible), @"observation_id":screen.observationID, @"capture_started_uptime":@(screen.captureStartedAt)}];
            XCTAssertEqual(entryEligible,index == 8); XCTAssertTrue(otherEligible);
            XCTAssertNil(feedback.pendingOperate); XCTAssertEqual(self.injection.attempts,2u);
            finishStep();
        }
        XCTAssertEqual(events(@"action_start",nil).count,2u); XCTAssertEqual(events(@"action_end",nil).count,2u);
        self.caseEvidence[@"entry_retry_after_expiry"] = @YES;
        self.caseEvidence[@"actualinjections"] = @(self.injection.attempts);
        self.caseEvidence[@"actual_injections"] = @(self.injection.attempts);
        XCTAssertEqual(events(@"action_blocked",nil).count,0u);
        XCTAssertEqual(events(@"exploration_outcome",@"protected_return").count,1u);
        XCTAssertEqual(events(@"exploration_outcome",@"observed_progress").count,0u);
        XCTAssertEqual(events(@"exploration_outcome",@"no_progress").count,0u);
        NSDictionary *metrics = [log.anomalies fields][@"anomalies"];
        XCTAssertEqualObjects(metrics[@"recovery_episodes_recovered"],@1);
        XCTAssertEqualObjects(metrics[@"recovery_episodes_unknown"],@0);
        self.caseEvidence[@"metrics"] = metrics;
        self.caseEvidence[@"graph"] = @{@"states":@(model.graph.states.count), @"transitions":@(model.graph.transitions.count),
            @"observations":@(model.graph.observationCount), @"selector_choice_count":@(model.selector.storedStepCount)};
        self.caseEvidence[@"verification_holds"] = @(verificationHolds);
        self.caseEvidence[@"elapsed_seconds"] = @(log.currentUptime - started);
        self.caseEvidence[@"expected_independent_facts"] = @{@"phase":@"home", @"total_touches":@2,
            @"open_activations":@1, @"close_activations":@1, @"other_activations":@0};
        XCTAssertLessThan(log.currentUptime - started,30.0);
        completed = YES;
    }
    @finally
    {
        [feedback interrupt]; [probe finish];
        [log recordEventType:@"task_end" fields:[log.anomalies fields]];
        [log finish]; [log.observationTrace finishAt:log.currentUptime];
        self.caseEvidence[@"trace_complete"] = @(log.observationTrace.complete);
        self.caseEvidence[@"event_file"] = log.filePath;
        self.caseEvidence[@"trace_file"] = log.observationTrace.filePath;
    }
    XCTAssertTrue(completed); XCTAssertTrue(log.observationTrace.complete);
    [self attachJSON:reads name:@"verification-reads"];
    self.caseEvidence[@"passed"] = @YES;
    [self attachJSON:self.caseEvidence name:@"verification-results"];
}

- (void)testAnonymousContentRecoveryUsesFreshBodyRoles
{
    PGEventLog *log=[[PGEventLog alloc] initWithDirectory:self.reportCaseDirectory]; [log enableObservationTrace];
    [log recordEventType:@"task_start" fields:@{@"bundle_id":@"com.peregrine.AnonymousRecoveryFixture",@"allows_restart":@NO,@"scope":@"controlled_anonymous_recovery"}];
    PGRecoveryProbe *probe=[[PGRecoveryProbe alloc] initWithLog:log];
    PGStepScreen *screen=[PGStepScreen new];screen.eventLog=log;
    PGOutsideGate *outside=[PGOutsideGate new];outside.eventLog=log;
    PGOverlayGate *overlay=[PGOverlayGate new];overlay.eventLog=log;
    PGImageGate *image=[PGImageGate new];image.eventLog=log;
    PGExecutionPolicy *policy=[[PGExecutionPolicy alloc] initWithAllowsRestart:NO];
    NSMutableArray *reads=[NSMutableArray array];
    for(NSUInteger index=0;index<6;index++)
    {
        [log traceKind:@"step" payload:@{@"component":@"anonymous_recovery_fixture",@"index":@(index)}];
        [screen discardTreeCache];
        [screen captureInApplication:self.fixture stubAlive:NO client:nil port:0 snapshotMode:YES correctClicks:NO segmentation:nil];
        XCTAssertFalse(screen.hierarchyUnread); XCTAssertTrue(screen.hierarchyInspected);XCTAssertTrue(screen.usePoints);
        XCTAssertEqualObjects(screen.source,@"snapshot");
        PGOverlayDecision *outer=[outside decisionForScreen:screen];
        XCTAssertEqual(outer.action,PGOverlayActionNone);
        PGOverlayDecision *cover=[overlay decisionForScreen:screen application:self.fixture];
        XCTAssertEqual(cover.action,PGOverlayActionNone);
        PGOverlayDecision *decision=[image decisionForScreen:screen application:self.fixture];
        [probe observeScreen:screen decision:decision foreground:self.fixture.state==XCUIApplicationStateRunningForeground];
        NSDictionary *identity=[PGRecoveryIdentity evidenceForScreen:screen salt:@"local-fixture-diagnostic"];
        [reads addObject:@{@"observation_id":screen.observationID,@"identity":identity[@"identity"],@"image_action":@(decision.action),
            @"body_text_paths":[screen.capturedSnapshot valueForKey:@"bodyTextPaths"] ?: NSNull.null}];
        if(index==0)
        {
            XCTAssertEqual(decision.action,PGOverlayActionOperate); XCTAssertNotNil(decision.operate);
            XCTAssertNotEqualObjects(decision.operate.act,@"WAIT");
            [policy observeTreeIntegrity:screen.treeIntegrity];[policy observeDecision:decision scene:@"image"];
            PGExecutionReceipt *receipt=nil;
            PGOperateResult result=[PGOperatePlayer traceOperate:decision.operate nodes:screen.nodes inApp:self.fixture cases:nil log:log
                timeoutMillis:8000 resolveElement:NO screen:screen.screenSize policy:policy receipt:&receipt];
            XCTAssertEqual(result,PGOperateResultSuccess);XCTAssertTrue(receipt.injectionAttempted);
            XCTAssertEqual(self.injection.attempts,1);XCTAssertTrue(log.recovery.awaitingObservation);
        }
        else
        {
            XCTAssertEqualObjects(identity[@"identity"][@"basis"],@"anchored_content");
            if(!log.recovery.active) break;
            [NSThread sleepForTimeInterval:0.55];
        }
    }
    XCTAssertFalse(log.recovery.active);XCTAssertEqual(self.injection.attempts,1);
    NSDictionary *metrics=[log.anomalies fields][@"anomalies"];
    XCTAssertEqualObjects(metrics[@"recovery_episodes_recovered"],@1);
    XCTAssertEqualObjects(metrics[@"recovery_episodes_unknown"],@0);
    // A real navigation bar containing two labels plus an anonymous body control
    // must not lend the navigation strings to the content identity.
    if(@available(iOS 16.4,*)) [self.fixture openURL:[NSURL URLWithString:@"peregrine-binding-fixture://chrome"]];
    [log traceKind:@"step" payload:@{@"component":@"anonymous_chrome_fixture"}];
    [screen discardTreeCache];
    [screen captureInApplication:self.fixture stubAlive:NO client:nil port:0 snapshotMode:YES correctClicks:NO segmentation:nil];
    NSError *rawError=nil;id<XCUIElementSnapshot> chromeRaw=[self.fixture snapshotWithError:&rawError];
    XCTAssertNotNil(chromeRaw);XCTAssertNil(rawError);
    NSUInteger chromeTexts=PGAnonymousRawNavigationTexts(chromeRaw,NO),anonymousControls=0;
    for(PGElementNode *node in screen.capturedSnapshot.nodes)
        if((node.clickable || node.interactive) && !node.label.length && !node.identifier.length) anonymousControls++;
    XCTAssertGreaterThanOrEqual(chromeTexts,2u);XCTAssertGreaterThanOrEqual(anonymousControls,1u);
    XCTAssertTrue(screen.capturedSnapshot.bodyAvailable);XCTAssertEqualObjects(screen.capturedSnapshot.navigationOnly,@NO);
    NSDictionary *chrome=[PGRecoveryIdentity evidenceForScreen:screen salt:@"local-fixture-diagnostic"];
    XCTAssertEqualObjects(chrome[@"identity"][@"basis"],@"unknown");
    XCTAssertEqualObjects(chrome[@"key"],@"");
    [log recordEventType:@"task_end" fields:[log.anomalies fields]];
    [log finish]; [log.observationTrace finishAt:[log currentUptime]];
    [self attachJSON:reads name:@"anonymous-reads"];
    [self attachJSON:@{@"metrics":metrics,@"chrome_identity":chrome,@"chrome_body_paths":[screen.capturedSnapshot valueForKey:@"bodyTextPaths"] ?: NSNull.null,
        @"chrome_preconditions":@{@"raw_navigation_texts":@(chromeTexts),@"anonymous_controls":@(anonymousControls),@"body_available":@(screen.capturedSnapshot.bodyAvailable)}}
        name:@"anonymous-results"];
    self.caseEvidence[@"passed"]=@YES;
}

- (void)testSourcePointEvidenceMatchesUIKitGroundTruth
{
    XCTSkipIf(![NSProcessInfo.processInfo.environment[@"PEREGRINE_HIT_TEST_FIXTURE"] isEqual:@"1"], @"Requires the standalone real UIKit/Stub fixture.");
    NSDictionary *contract = [self hitFixtureContractCheckingSource:NO];
    NSDictionary *initial = [self hitFixtureJSON:@"hit.fixture.facts"];
    XCTAssertEqualObjects(initial[@"total_touches"],@0);
    // Explicit test fault setup: intentionally touch the two denied points on a
    // fresh process. This is independent UIKit ground truth, not exploration.
    for(NSString *key in @[@"intercepted", @"outside_parent"])
    {
        NSArray *point = contract[@"ground_truth_points"][key];
        XCTAssertEqual(point.count,2u);
        XCUICoordinate *coordinate = [[self.fixture coordinateWithNormalizedOffset:CGVectorMake(0,0)]
            coordinateWithOffset:CGVectorMake([point[0] doubleValue],[point[1] doubleValue])];
        [coordinate tap];
    }
    NSDictionary *facts = [self hitFixtureJSON:@"hit.fixture.facts"];
    [self attachJSON:facts name:@"actual-target-facts"];
    XCTAssertEqualObjects(facts[@"contract"],contract);
    XCTAssertEqualObjects(facts[@"activations"], (@{@"hit.primary":@0,@"hit.intercepted":@0,@"hit.clipped_cover":@0,@"hit.outside_parent":@0}));
    XCTAssertEqualObjects(facts[@"total_touches"],@2);
    XCTAssertEqualObjects(facts[@"interceptor_count"],@1);
    XCTAssertEqualObjects(facts[@"trap_count"],@1);
    XCTAssertEqual(self.injection.attempts,2u);
    self.caseEvidence[@"controlled_negative_points"] = @YES;
    self.caseEvidence[@"passed"] = @YES;
}
@end
