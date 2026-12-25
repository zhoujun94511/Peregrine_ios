// Host-constructed PUBLIC XCUI snapshots, never recorded device observations.
// Only snapshotWithError: is replaced. PGSnapshotTree/SystemPicker/OutsideGate/
// ExecutionPolicy below are linked production implementations.
#import <Foundation/Foundation.h>
#import <CoreFoundation/CoreFoundation.h>
#import "PGSnapshotTree.h"
#import "PGSystemPicker.h"
#import "PGOutsideGate.h"
#import "PGOverlayRules.h"
#import "PGExecutionPolicy.h"
#import "PGImageGate.h"
#import "PGCaseSchedule.h"
#import "PGObservationTrace.h"
#import "PGElementExclusion.h"
#import "PGActionFilter.h"
#import "PGVisualControlEvidence.h"
#import "PGTargetReadiness.h"
#import "PGOperateSelector.h"
#if __has_include("PGTransitionGate.h")
#import "PGTransitionGate.h"
#define PG_HAS_TRANSITION_GATE 1
// Keep this harness buildable while the shared runtime header is being updated.
@interface PGTransitionGate (PGHostInterruptionAPI)
- (void)interruptForScene:(NSString *)scene;
- (void)interruptForDecision:(PGOverlayDecision *)decision scene:(NSString *)scene;
@end
#else
#define PG_HAS_TRANSITION_GATE 0
#endif
// Typed declaration permits the unchanged old API to compile. Dispatch is
// conditional on the real class implementing the new selector, never emulated.
@interface PGOverlayGate (PGHostPurchaseEvidence)
- (BOOL)nodesArePurchaseOnly:(NSArray<PGElementNode *> *)nodes;
@end
@interface PGSnapshotTree (PGHostStructureAPI)
+ (NSArray<PGElementNode *> *)pixelNodes:(NSArray<PGElementNode *> *)pixels avoidingDisabledInSnapshotNodes:(NSArray<PGElementNode *> *)nodes pixelSize:(CGSize)pixelsSize screenSize:(CGSize)screenSize;
+ (NSArray<PGElementNode *> *)nodesFromApplication:(XCUIApplication *)application pageName:(NSString **)pageName outsideApp:(BOOL *)outsideApp navigationOnly:(BOOL *)navigationOnly;
+ (NSArray<PGElementNode *> *)nodesFromApplication:(XCUIApplication *)application pageName:(NSString **)pageName outsideApp:(BOOL *)outsideApp navigationOnly:(BOOL *)navigationOnly bodyAvailable:(BOOL *)bodyAvailable;
+ (NSArray<PGElementNode *> *)nodesFromApplication:(XCUIApplication *)application pageName:(NSString **)pageName outsideApp:(BOOL *)outsideApp navigationOnly:(BOOL *)navigationOnly bodyAvailable:(BOOL *)bodyAvailable exclusion:(PGElementExclusion *)exclusion;
@end
@interface PGStepScreen ()
@property (nonatomic, strong) PGStepSnapshot *fixtureSnapshot;
@property (nonatomic) NSUInteger fixtureSnapshotCalls;
@property (nonatomic, copy) NSString *fixtureConverterAPI;
@end

@implementation NSValue (PGHostCGPoint)
+ (NSValue *)valueWithCGPoint:(CGPoint)point { return [NSValue valueWithBytes:&point objCType:@encode(CGPoint)]; }
- (CGPoint)CGPointValue { CGPoint point; [self getValue:&point size:sizeof(point)]; return point; }
@end
@implementation PGStepSnapshot
@end
// Property carrier only, as in observation_trace_scenarios.m. This harness does
// not compile PGStepScreen.m, execute its capture/cache, or replay PGTestRun.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wincomplete-implementation"
@implementation PGStepScreen
- (NSArray<PGElementNode *> *)explorationNodes {return self.nodes;}
@synthesize fixtureSnapshot = _fixtureSnapshot;
@synthesize fixtureSnapshotCalls = _fixtureSnapshotCalls;
@synthesize fixtureConverterAPI = _fixtureConverterAPI;
- (PGStepSnapshot *)capturedSnapshot { return self.fixtureSnapshot; }
- (PGStepSnapshot *)snapshotInApplication:(XCUIApplication *)application
{
    self.fixtureSnapshotCalls++;
    if(self.fixtureSnapshot) return self.fixtureSnapshot;
    @throw [NSException exceptionWithName:@"UnexpectedCapture" reason:@"No host fixture snapshot supplied" userInfo:nil];
}
@end
#pragma clang diagnostic pop

// Deliberately no visible/hidden property: the public snapshot protocol does
// not expose that read. Production infers visible=YES from retained geometry.
@interface PGHostPublicSnapshot : NSObject <XCUIElementSnapshot>
@property (nonatomic) CGRect frame;
@property (nonatomic, copy) NSString *identifier;
@property (nonatomic, copy) NSString *label;
@property (nonatomic, strong) id value;
@property (nonatomic, copy) NSArray<id<XCUIElementSnapshot>> *children;
@property (nonatomic) XCUIElementType elementType;
@property (nonatomic, getter=isEnabled) BOOL enabled;
@end
@implementation PGHostPublicSnapshot
@end
@interface PGSnapshotApplication : XCUIApplication
@property PGHostPublicSnapshot *root;
@property NSError *readError;
@property BOOL throwsOnRead;
@property NSUInteger reads;
@end
@implementation PGSnapshotApplication
- (id<XCUIElementSnapshot>)snapshotWithError:(NSError **)error
{
    self.reads++;
    if(self.throwsOnRead) @throw [NSException exceptionWithName:@"SnapshotReadFailure" reason:@"host snapshot transport threw" userInfo:nil];
    if(error) *error = self.readError;
    return self.root;
}
@end

static id JSONValue(id value) { return value ?: NSNull.null; }
static void Require(BOOL condition, NSString *reason)
{
    if(!condition) @throw [NSException exceptionWithName:@"PipelineAssertion" reason:reason userInfo:nil];
}
static PGHostPublicSnapshot *Snapshot(XCUIElementType type, NSString *identifier, NSString *label, CGRect frame, NSArray *children)
{
    PGHostPublicSnapshot *s = [PGHostPublicSnapshot new];
    s.elementType = type; s.identifier = identifier; s.label = label;
    s.frame = frame; s.children = children ?: @[]; s.enabled = YES;
    return s;
}
static PGHostPublicSnapshot *Root(NSArray *children)
{
    return Snapshot(XCUIElementTypeApplication, @"host.target", @"", CGRectMake(0, 0, 390, 844), children);
}
static PGHostPublicSnapshot *PlatformMarker(NSString *label)
{
    return Snapshot(XCUIElementTypeImage, @"PickerOnboardingHeaderViewIcon", label, CGRectMake(32, 134, 38, 38), nil);
}
static PGHostPublicSnapshot *Button(NSString *label)
{
    return Snapshot(XCUIElementTypeButton, @"app.continue", label, CGRectMake(30, 740, 330, 54), nil);
}
static NSDictionary *SnapshotFields(PGHostPublicSnapshot *s)
{
    NSMutableArray *children = [NSMutableArray array];
    for(PGHostPublicSnapshot *child in s.children) [children addObject:SnapshotFields(child)];
    return @{@"identifier": JSONValue(s.identifier), @"label": JSONValue(s.label), @"value": JSONValue(s.value),
        @"elementType": @(s.elementType), @"frame": @[@(s.frame.origin.x), @(s.frame.origin.y), @(s.frame.size.width), @(s.frame.size.height)], @"children": children};
}
static NSDictionary *NodeFields(PGElementNode *n)
{
    return @{@"identifier": n.identifier, @"label": n.label, @"value": n.value, @"type": n.type,
        @"controller": n.controller, @"path": n.path, @"visible": @(n.visible), @"clickable": @(n.clickable),
        @"interactive": @(n.interactive), @"scrollable": @(n.scrollable),
        @"rect": @[@(n.rect.left), @(n.rect.top), @(n.rect.width), @(n.rect.height)]};
}
static NSString *Denial(PGExecutionPolicy *policy, PGOperate *op, NSArray *nodes, BOOL resolve)
{
    return [policy denialForOperate:op nodes:nodes foreground:YES resolveElement:resolve];
}
static NSDictionary *Probe(PGHostPublicSnapshot *root, NSError *readError, BOOL throwsOnRead)
{
    PGResetTestTransport();
    PGSnapshotApplication *app = [PGSnapshotApplication new];
    app.root = root; app.readError = readError; app.throwsOnRead = throwsOnRead;
    NSMutableDictionary *audit = [@{@"input": JSONValue(root ? SnapshotFields(root) : nil),
        @"boundary_error": JSONValue(readError.localizedDescription), @"boundary_throws": @(throwsOnRead)} mutableCopy];
    NSArray<PGElementNode *> *nodes = nil;
    NSString *page = nil;
    BOOL outside = NO;
    NSException *failure = nil;
    @try { nodes = [PGSnapshotTree nodesFromApplication:app pageName:&page outsideApp:&outside]; }
    @catch(NSException *exception) { failure = exception; }
    audit[@"snapshot_reads"] = @(app.reads);
    audit[@"conversion_readable"] = @(failure == nil);
    audit[@"failure"] = failure ? @{@"name": failure.name, @"reason": JSONValue(failure.reason)} : NSNull.null;
    audit[@"page"] = JSONValue(page); audit[@"converter_outside"] = @(outside);
    NSMutableArray *fields = [NSMutableArray array];
    for(PGElementNode *n in nodes) [fields addObject:NodeFields(n)];
    // null distinguishes a failed read from a genuinely empty converted tree.
    audit[@"nodes"] = nodes ? fields : (id)NSNull.null;
    PGOutsideGate *gate = [PGOutsideGate new];
    PGExecutionPolicy *policy = [[PGExecutionPolicy alloc] initWithAllowsRestart:NO];
    if(failure)
    {
        audit[@"picker"] = NSNull.null; audit[@"outside_gate"] = NSNull.null;
        // Explicit policy API check; NOT a claim that production PGStepScreen's
        // exception adapter or the runner's cover timer executed in this host.
        [policy holdForScene:@"unreadable"];
        audit[@"policy_route"] = @"holdForScene:unreadable (host handoff)";
    }
    else
    {
        PGStepScreen *screen = [PGStepScreen new];
        screen.source = @"snapshot";
        screen.nodes = nodes; screen.activity = page; screen.outside = outside;
        screen.screenSize = CGSizeMake(390, 844);
        // PGSystemPicker accepts controller metadata, not untrusted page titles.
        // Preserve converter-established outside/canonical evidence after pruning.
        NSString *controller = [screen.source isEqual:@"stub"] || screen.outside ? screen.activity : nil;
        audit[@"picker_controller_input"] = JSONValue(controller);
        audit[@"picker"] = @([PGSystemPicker photosPickerInNodes:nodes activity:controller]);
        PGOverlayDecision *decision = [gate decisionForScreen:screen];
        audit[@"outside_gate"] = @{@"action": @(decision.action), @"outside": @(screen.outside), @"source": screen.source,
            @"operate": JSONValue(decision.operate.dictionary)};
        // Mirror only the documented API handoff: a geometric cover is held by
        // the runner before its gate chain, not cleared by an OutsideGate None.
        if(outside) { [policy holdForScene:@"outside"]; audit[@"policy_route"] = @"holdForScene:outside (host handoff)"; }
        else { [policy observeDecision:decision scene:@"outside"]; audit[@"policy_route"] = @"observeDecision:outside (host handoff)"; }
    }
    audit[@"protected_scene"] = @(policy.protectedScene);
    audit[@"policy_scene"] = policy.scene;
    PGOperate *ordinary = [PGOperate new]; ordinary.act = @"CLICK";
    ordinary.text = @"ordinary content"; ordinary.rect = (PGElementRect){40, 740, 40, 40};
    audit[@"ordinary_click_denial"] = JSONValue(Denial(policy, ordinary, nodes, NO));
    if(policy.protectedScene)
    {
        PGOperate *dismiss = [gate dismissCoveringScreen:CGSizeMake(390, 844)];
        audit[@"dedicated_return"] = dismiss.dictionary;
        audit[@"return_before_permit_denial"] = JSONValue(Denial(policy, dismiss, nodes, NO));
        [policy authorizeCoverDismissal:dismiss];
        audit[@"return_after_permit_denial"] = JSONValue(Denial(policy, dismiss, nodes, NO));
        audit[@"ordinary_after_permit_denial"] = JSONValue(Denial(policy, ordinary, nodes, NO));
        audit[@"return_element_resolution_denial"] = JSONValue(Denial(policy, dismiss, nodes, YES));
        PGOperate *copy = [PGOperate operateFromDictionary:dismiss.dictionary];
        audit[@"copied_return_denial"] = JSONValue(Denial(policy, copy, nodes, NO));
        [policy finishOperate:dismiss];
        audit[@"return_after_finish_denial"] = JSONValue(Denial(policy, dismiss, nodes, NO));
    }
    audit[@"injections"] = @(PGTestTapCount);
    return audit;
}
// Independent normalized-input probe. This does NOT execute PGSnapshotTree and
// must not be counted as evidence of stub/screenshot/corrected conversion.
static NSDictionary *GateSourceProbe(NSString *source, NSString *activity)
{
    PGResetTestTransport();
    PGElementNode *node = [PGElementNode new];
    node.type = @"Button"; node.identifier = @"app.photo"; node.label = @"Choose photo";
    node.value = @""; node.controller = activity; node.path = @"app.photo";
    node.rect = (PGElementRect){30, 740, 330, 54};
    node.visible = node.clickable = node.interactive = YES; node.children = @[];
    PGStepScreen *screen = [PGStepScreen new];
    screen.source = source; screen.activity = activity; screen.nodes = @[node];
    screen.screenSize = CGSizeMake(390, 844); screen.outside = NO;
    NSString *controller = [source isEqual:@"stub"] || screen.outside ? activity : nil;
    BOOL picker = [PGSystemPicker photosPickerInNodes:screen.nodes activity:controller];
    PGOutsideGate *gate = [PGOutsideGate new];
    PGOverlayDecision *decision = [gate decisionForScreen:screen];
    PGExecutionPolicy *policy = [[PGExecutionPolicy alloc] initWithAllowsRestart:NO];
    [policy observeDecision:decision scene:@"outside"];
    PGOperate *click = [PGOperate clickOnNode:node];
    NSMutableDictionary *a = [@{@"fixture_kind": @"normalized gate input; converter NOT executed",
        @"source": source, @"activity": activity, @"input_outside": @NO, @"node": NodeFields(node),
        @"picker_controller_input": JSONValue(controller), @"picker": @(picker),
        @"gate_action": @(decision.action), @"gate_outside": @(screen.outside),
        @"gate_operate": JSONValue(decision.operate.dictionary), @"policy_protected": @(policy.protectedScene),
        @"ordinary_click_denial": JSONValue(Denial(policy, click, screen.nodes, NO))} mutableCopy];
    if(policy.protectedScene)
    {
        PGOperate *dismiss = [gate dismissCoveringScreen:screen.screenSize];
        a[@"dedicated_return"] = dismiss.dictionary;
        a[@"return_before_permit_denial"] = JSONValue(Denial(policy, dismiss, screen.nodes, NO));
        [policy authorizeCoverDismissal:dismiss];
        a[@"return_after_permit_denial"] = JSONValue(Denial(policy, dismiss, screen.nodes, NO));
        a[@"ordinary_after_permit_denial"] = JSONValue(Denial(policy, click, screen.nodes, NO));
    }
    a[@"injections"] = @(PGTestTapCount);
    return a;
}
static void Check(NSDictionary *a, BOOL unread, BOOL outside, BOOL picker)
{
    Require([a[@"snapshot_reads"] integerValue] == 1, @"real converter must read exactly one public root snapshot");
    Require([a[@"injections"] integerValue] == 0, @"policy tests must not inject input");
    Require([a[@"conversion_readable"] boolValue] == !unread, @"nil/failed snapshot must remain unreadable, never an empty ordinary page");
    if(!unread)
    {
        Require([a[@"converter_outside"] boolValue] == outside, @"converter outside classification disagrees with expected platform/geometry evidence");
        Require([a[@"picker"] boolValue] == picker, @"ordinary app words/navigation titles are not controller ownership; platform identifiers must survive conversion");
        NSDictionary *gate = a[@"outside_gate"];
        Require([gate[@"action"] integerValue] == (picker ? PGOverlayActionForeground : PGOverlayActionNone), @"OutsideGate must return picker through its dedicated foreground path without content click");
        Require([gate[@"outside"] boolValue] == outside, @"OutsideGate lost outside state");
        Require(gate[@"operate"] == NSNull.null, @"picker/geometry detection must not select a content control");
    }
    BOOL protected = unread || outside || picker;
    Require([a[@"protected_scene"] boolValue] == protected, @"policy protection must follow real conversion/gate output");
    if(protected)
    {
        Require([a[@"ordinary_click_denial"] isEqual:@"protected_scene"], @"protected page allowed ordinary content click");
        Require([a[@"return_before_permit_denial"] isEqual:@"protected_scene"], @"return self-authorized before dedicated permit");
        Require(a[@"return_after_permit_denial"] == NSNull.null, @"dedicated covering return was not permitted");
        Require([a[@"dedicated_return"][@"act"] isEqual:@"SWIPE"], @"dedicated return must be cover dismissal, not picker acknowledgement");
        Require([a[@"ordinary_after_permit_denial"] isEqual:@"protected_scene"], @"ordinary click borrowed return permit");
        Require([a[@"return_element_resolution_denial"] isEqual:@"protected_element_resolution"], @"return must remain coordinate-only");
        Require([a[@"copied_return_denial"] isEqual:@"protected_scene"], @"copied return borrowed dedicated permit");
        Require([a[@"return_after_finish_denial"] isEqual:@"protected_scene"], @"consumed return permit was reusable");
    }
    else Require(a[@"ordinary_click_denial"] == NSNull.null, @"ordinary app page unnecessarily blocked");
}

// Normalized current-capture input to the dedicated cover-return API. This
// group does not claim to execute PGStepScreen's acquisition/cache or timers.
static PGElementNode *ReturnNode(NSString *identifier, NSString *label, PGElementRect rect)
{
    PGElementNode *node = [PGElementNode new];
    node.type = @"Button"; node.identifier = identifier; node.label = label;
    node.value = @""; node.controller = @"Peregrine.SystemPhotosPicker";
    node.rect = rect; node.visible = node.clickable = node.interactive = YES;
    node.children = @[]; node.path = identifier;
    return node;
}
static NSDictionary *CoverReturnProbe(NSString *variant)
{
    PGResetTestTransport();
    BOOL document = [variant hasPrefix:@"document_"];
    if(document) variant = [variant substringFromIndex:@"document_".length];
    // DocumentsUI's observed Cancel has no identifier. Photos continues to
    // require its exact Cancel identifier; these fixtures must not merge them.
    PGElementNode *cancel = ReturnNode(document ? @"" : @"Cancel", @"取消", (PGElementRect){20, 66, 36, 36});
    PGElementNode *banner = ReturnNode(@"", @"关闭", (PGElementRect){350, 132, 30, 22});
    PGElementNode *learn = ReturnNode(@"", @"进一步了解…", (PGElementRect){82, 221, 97, 20});
    PGStepSnapshot *snapshot = [PGStepSnapshot new];
    snapshot.outside = YES; snapshot.pageName = document ? @"Peregrine.SystemDocumentPicker" : @"Peregrine.SystemPhotosPicker";
    snapshot.nodes = document ? @[learn, cancel] : @[banner, learn, cancel];
    if(document)
    {
        learn.label = @"Open document";
        for(PGElementNode *node in snapshot.nodes) node.controller = snapshot.pageName;
    }
    if([variant isEqual:@"localized"]) cancel.label = @"Abbrechen";
    if([variant isEqual:@"missing"]) snapshot.nodes = @[banner, learn];
    if([variant isEqual:@"label_only"]) cancel.identifier = @"";
    if([variant isEqual:@"ordinary"])
    {
        snapshot.outside = NO;
        if(document) snapshot.pageName = @"Files";
    }
    if([variant isEqual:@"failed"]) snapshot.failure = @"unreadable";
    if([variant isEqual:@"different_cover"]) snapshot.pageName = @"Example.Dialog";
    if([variant isEqual:@"duplicate"])
    {
        PGElementNode *second = ReturnNode(document ? @"" : @"Cancel", document ? @"取消" : @"Cancel", (PGElementRect){300,66,36,36});
        second.controller = snapshot.pageName;
        snapshot.nodes = @[cancel, second];
    }
    if([variant isEqual:@"offscreen"]) cancel.rect = (PGElementRect){-20,66,36,36};
    if([variant isEqual:@"bottom"]) cancel.rect = (PGElementRect){20,700,36,36};
    if([variant isEqual:@"hidden"]) cancel.visible = NO;
    if([variant isEqual:@"nonbutton"]) cancel.type = @"StaticText";
    if([variant isEqual:@"disabled"]) cancel.clickable = NO;
    if([variant isEqual:@"giant"]) cancel.rect = (PGElementRect){20,66,300,36};
    PGOutsideGate *gate = [PGOutsideGate new];
    PGOperate *dismiss = [gate dismissCoveringScreen:CGSizeMake(402,874) snapshot:[variant isEqual:@"nil"] ? nil : snapshot];
    PGExecutionPolicy *policy = [[PGExecutionPolicy alloc] initWithAllowsRestart:NO];
    [policy holdForScene:@"outside"];
    NSString *before = Denial(policy, dismiss, @[], NO);
    [policy authorizeCoverDismissal:dismiss];
    PGOperate *content = [PGOperate clickOnNode:learn];
    NSMutableArray *snapshotNodes = [NSMutableArray array];
    for(PGElementNode *node in snapshot.nodes) [snapshotNodes addObject:NodeFields(node)];
    NSDictionary *a = @{@"fixture_kind": @"normalized current snapshot, not capture/cache/timer execution",
        @"variant": variant, @"document": @(document), @"page": snapshot.pageName,
        @"snapshot_outside": @(snapshot.outside), @"snapshot_nodes": snapshotNodes,
        @"nodes": @[NodeFields(cancel),NodeFields(banner),NodeFields(learn)],
        @"operate": dismiss.dictionary, @"before": JSONValue(before),
        @"after": JSONValue(Denial(policy, dismiss, @[], NO)),
        @"content_denial": JSONValue(Denial(policy, content, snapshot.nodes, NO)),
        @"element_denial": JSONValue(Denial(policy, dismiss, @[], YES)),
        @"query_id": JSONValue(dismiss.queryIdentifier), @"query_text": JSONValue(dismiss.queryText), @"injections": @(PGTestTapCount)};
    return a;
}

// Reconstructed from normalized observations 278/302, NOT original public
// trees. NavigationBar ancestry/frames are supplied here to exercise structure;
// normalized records do not retain their historical parent/child hierarchy.
static PGHostPublicSnapshot *NavigationShell(BOOL tabs)
{
    NSMutableArray *controls = [NSMutableArray arrayWithObject:Snapshot(XCUIElementTypeButton,
        tabs ? @"Cancel" : @"", @"取消", CGRectMake(20,66,36,36), nil)];
    if(tabs)
    {
        [controls addObject:Snapshot(XCUIElementTypeButton, @"", @"照片", CGRectMake(138,60,63,48), nil)];
        [controls addObject:Snapshot(XCUIElementTypeButton, @"", @"精选集", CGRectMake(201,60,63,48), nil)];
    }
    PGHostPublicSnapshot *bar = Snapshot(XCUIElementTypeNavigationBar, @"", tabs ? @"照片" : @"PUPickerUnavailableView",
        CGRectMake(0,44,402,64), @[Snapshot(XCUIElementTypeOther, @"", @"", CGRectMake(0,44,402,64), controls)]);
    NSMutableArray *children = [NSMutableArray arrayWithObject:bar];
    // Observation 302 does not establish the close button's ancestry. Keep
    // it OUTSIDE the constructed bar, in the upper header band.
    if(tabs) [children addObject:Snapshot(XCUIElementTypeButton,@"",@"关闭",CGRectMake(350,132,30,22),nil)];
    if(!tabs) [children addObject:Snapshot(XCUIElementTypeStaticText, @"", @"正在载入…", CGRectMake(165,489,72,18), nil)];
    return Snapshot(XCUIElementTypeApplication, @"host.target", @"", CGRectMake(0,0,402,874), children);
}
static PGStepScreen *NavigationScreenExcluding(PGHostPublicSnapshot *root, NSString *observationID, PGElementExclusion *exclusion)
{
    PGSnapshotApplication *app = [PGSnapshotApplication new]; app.root = root;
    NSString *page = nil; BOOL outside = NO, navigationOnly = NO, bodyAvailable = NO;
    BOOL structured = [PGSnapshotTree respondsToSelector:@selector(nodesFromApplication:pageName:outsideApp:navigationOnly:)];
    BOOL bodyStructure = [PGSnapshotTree respondsToSelector:@selector(nodesFromApplication:pageName:outsideApp:navigationOnly:bodyAvailable:)];
    BOOL exclusionStructure = [PGSnapshotTree respondsToSelector:@selector(nodesFromApplication:pageName:outsideApp:navigationOnly:bodyAvailable:exclusion:)];
    NSArray *nodes = exclusionStructure ? [PGSnapshotTree nodesFromApplication:app pageName:&page outsideApp:&outside navigationOnly:&navigationOnly bodyAvailable:&bodyAvailable exclusion:exclusion] : bodyStructure ? [PGSnapshotTree nodesFromApplication:app pageName:&page outsideApp:&outside navigationOnly:&navigationOnly bodyAvailable:&bodyAvailable] : structured ? [PGSnapshotTree nodesFromApplication:app pageName:&page outsideApp:&outside navigationOnly:&navigationOnly]
        : [PGSnapshotTree nodesFromApplication:app pageName:&page outsideApp:&outside];
    // Before the new converter overload, production StepScreen filters nodes
    // after conversion without recalculating metadata. Use the real exclusion
    // APIs for that old handoff; never infer structure from the flat result.
    if(!exclusionStructure && exclusion != nil)
        nodes = [exclusion nodes:nodes clearOfCovers:[exclusion coversInNodes:nodes]];
    PGStepSnapshot *snapshot = [PGStepSnapshot new]; snapshot.nodes = nodes; snapshot.pageName = page; snapshot.outside = outside;
    if(structured) [snapshot setValue:@(navigationOnly) forKey:@"navigationOnly"];
    if(bodyStructure) [snapshot setValue:@(bodyAvailable) forKey:@"bodyAvailable"];
    if([snapshot respondsToSelector:NSSelectorFromString(@"setSourceObservationID:")])
        [snapshot setValue:observationID forKey:@"sourceObservationID"];
    PGStepScreen *screen = [PGStepScreen new]; screen.fixtureSnapshot = snapshot;
    screen.exclusion = exclusion;
    screen.fixtureConverterAPI = exclusionStructure ? @"converter_with_exclusion" : @"legacy_converter_then_real_exclusion";
    screen.source = @"snapshot"; screen.observationID = observationID;
    screen.activity = page; screen.nodes = nodes; screen.outside = outside;
    screen.screenSize = root.frame.size; screen.pixelSize = root.frame.size;
    screen.fingerprint = 0x278302; screen.usePoints = YES; screen.hierarchyInspected = YES;
    Require(app.reads == 1, @"structure and nodes must share one production snapshot read");
    return screen;
}
static PGStepScreen *NavigationScreen(PGHostPublicSnapshot *root, NSString *observationID)
{
    return NavigationScreenExcluding(root,observationID,nil);
}
// This is an API handoff, with no host copy of the evidence predicate. The
// legacy branch reproduces the runner entry point before the new API exists.
static NSString *NavigationHandoff(id transition, PGOverlayDecision *decision, NSString *scene)
{
#if PG_HAS_TRANSITION_GATE
    if([transition respondsToSelector:@selector(interruptForDecision:scene:)])
    {
        [transition interruptForDecision:decision scene:scene];
        return @"interruptForDecision:scene:";
    }
    Require([transition respondsToSelector:@selector(interruptForScene:)], @"production interruption API missing");
    [transition interruptForScene:scene];
    return @"interruptForScene:legacy";
#else
    return @"unavailable";
#endif
}
// Explicit host orchestration of real gates in runner order. There is no
// fallback navigation detector in this test when the production gate is absent.
static PGOverlayDecision *NavigationPipeline(PGStepScreen *screen, id transition, NSString **scene, NSMutableArray *calls)
{
    PGSnapshotApplication *application = [PGSnapshotApplication new]; application.throwsOnRead = YES;
    [calls addObject:@"outside"]; *scene = @"outside";
    PGOverlayDecision *decision = [[PGOutsideGate new] decisionForScreen:screen];
    if(decision.action == PGOverlayActionNone)
    {
        [calls addObject:@"overlay"]; *scene = @"overlay";
        decision = [[PGOverlayGate new] decisionForScreen:screen application:application];
    }
    if(decision.action == PGOverlayActionNone)
    {
        [calls addObject:@"image"]; *scene = @"image";
        decision = [[PGImageGate new] decisionForScreen:screen application:application];
    }
#if PG_HAS_TRANSITION_GATE
    if(decision.action != PGOverlayActionNone)
    {
        [calls addObject:NavigationHandoff(transition, decision, *scene)];
        [calls addObject:[@"interrupt:" stringByAppendingString:*scene]];
    }
    if(decision.action == PGOverlayActionNone)
    {
        [calls addObject:@"transition"]; *scene = @"navigation_transition";
        decision = [transition decisionForScreen:screen application:application];
    }
#endif
    return decision;
}
static id NavigationGate(NSTimeInterval (^clock)(void))
{
#if PG_HAS_TRANSITION_GATE
    return [[PGTransitionGate alloc] initWithClock:clock];
#else
    return nil;
#endif
}
static NSDictionary *NavigationBaseline(BOOL tabs)
{
    PGResetTestTransport();
    PGHostPublicSnapshot *root = NavigationShell(tabs);
    PGStepScreen *screen = NavigationScreen(root, @"fixture-navigation-1");
    NSMutableArray *calls = [NSMutableArray array]; NSString *scene = nil;
    PGOverlayDecision *decision = NavigationPipeline(screen, NavigationGate(^{ return 100.0; }), &scene, calls);
    PGExecutionPolicy *policy = [[PGExecutionPolicy alloc] initWithAllowsRestart:NO];
    [policy observeDecision:decision scene:scene];
    PGOperate *click = [PGOperate operateFromDictionary:@{@"act": @"CLICK", @"pos": @[@38,@84,@1,@1], @"text": @"ordinary navigation content"}];
    NSMutableArray *nodes = [NSMutableArray array]; for(PGElementNode *n in screen.nodes) [nodes addObject:NodeFields(n)];
    return @{@"input": SnapshotFields(root), @"nodes": nodes, @"calls": calls, @"scene": scene,
        @"production_transition_available": @(PG_HAS_TRANSITION_GATE), @"decision_action": @(decision.action),
        @"decision_operate": JSONValue(decision.operate.dictionary), @"protected_scene": @(policy.protectedScene),
        @"ordinary_click_denial": JSONValue(Denial(policy, click, screen.nodes, NO)),
        @"fixture_provenance": @"public tree reconstructed from normalized 278/302 shapes; NavigationBar ancestry is constructed, not historical raw capture",
        @"injections": @(PGTestTapCount)};
}

static id SnapshotField(PGStepSnapshot *snapshot, NSString *name)
{
    return [snapshot respondsToSelector:NSSelectorFromString(name)] ? [snapshot valueForKey:name] : nil;
}
static NSDictionary *NavigationFields(PGStepScreen *screen)
{
    NSMutableArray *nodes = [NSMutableArray array];
    for(PGElementNode *n in screen.nodes) [nodes addObject:NodeFields(n)];
    return @{@"navigationOnly": JSONValue(SnapshotField(screen.fixtureSnapshot, @"navigationOnly")),
        @"bodyAvailable": JSONValue(SnapshotField(screen.fixtureSnapshot, @"bodyAvailable")),
        @"sourceObservationID": JSONValue(SnapshotField(screen.fixtureSnapshot, @"sourceObservationID")),
        @"observationID": JSONValue(screen.observationID), @"page": JSONValue(screen.activity),
        @"source": screen.source, @"nodes": nodes, @"converter_api": screen.fixtureConverterAPI ?: @"unknown",
        @"exclusion_names": screen.exclusion.names ?: @[]};
}
static PGOverlayDecision *NavigationObserve(id gate, PGStepScreen *screen, NSMutableDictionary *audit, NSString *key)
{
    NSMutableArray *calls = [NSMutableArray array]; NSString *scene = nil;
    PGOverlayDecision *d = NavigationPipeline(screen, gate, &scene, calls);
    audit[key] = @{@"calls": calls, @"scene": scene, @"screen": NavigationFields(screen),
        @"action": @(d.action), @"operate": JSONValue(d.operate.dictionary),
        @"fixture_snapshot_calls": @(screen.fixtureSnapshotCalls), @"outcome_scene": JSONValue(d.outcomeScene)};
    if([scene isEqual:@"navigation_transition"]) Require(d.outcomeScene==nil, @"unknown transition cannot claim a known scene outcome or recovery credit");
    return d;
}
static void CheckDecision(PGOverlayDecision *decision, NSString *act)
{
    if(act == nil) Require(decision.action == PGOverlayActionNone && decision.operate == nil, @"body / unheld ordinary screen must pass as None");
    else Require(decision.action == PGOverlayActionOperate && [decision.operate.act isEqual:act],
        [NSString stringWithFormat:@"expected protected %@, got action %ld %@", act, (long)decision.action, decision.operate.act]);
}
static NSDictionary *Command(NSString *act)
{
    return @{@"act": act, @"text": @"fixture safe content", @"pos": @[@38,@84,@1,@1],
        // Command input cannot grant itself gate provenance or a sealed permit.
        @"recoverySource": @"navigation_transition", @"scene": @"navigation_transition", @"protectedScene": @NO};
}
static void CheckPolicy(PGOverlayDecision *decision, PGStepScreen *screen, BOOL protected, NSMutableDictionary *audit)
{
    PGExecutionPolicy *policy = [[PGExecutionPolicy alloc] initWithAllowsRestart:NO];
    [policy observeDecision:decision scene:@"navigation_transition"];
    audit[@"policy_protected"] = @(policy.protectedScene);
    NSMutableArray *matrix = [NSMutableArray array]; audit[@"policy_matrix"] = matrix;
    for(NSString *source in @[@"ordinary", @"remote", @"case"])
        for(NSString *act in @[@"CLICK", @"TYPE", @"SWIPE", @"WAIT"])
        {
            PGOperate *op;
            if([source isEqual:@"ordinary"]) { op = [PGOperate new]; op.act = act; op.text = @"fixture safe content"; op.rect = (PGElementRect){38,84,1,1}; }
            else if([source isEqual:@"remote"])
            {
                NSData *data = [NSJSONSerialization dataWithJSONObject:Command(act) options:0 error:NULL];
                op = [PGOperate operateFromCommand:[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding]];
            }
            else
            {
                PGCaseSchedule *schedule = [[PGCaseSchedule alloc] initWithCases:@[@{@"name": @"fixture", @"steps": @[Command(act)]}]];
                op = [schedule dueOperateAt:NSDate.date allowsRestart:NO];
            }
            Require([op.act isEqual:act], @"must exercise production command/case parser, not a missing action");
            NSString *denial = Denial(policy, op, screen.nodes, NO);
            [matrix addObject:@{@"source": source, @"act": op.act, @"denial": JSONValue(denial)}];
            BOOL blocked = protected && ![act isEqual:@"WAIT"];
            Require(blocked ? [denial isEqual:@"protected_scene"] : denial == nil,
                @"ordinary, remote and case permissions must follow the production gate; WAIT stays permitted");
        }
    Require(policy.protectedScene == protected, @"policy protection disagrees with production gate");
    Require(PGTestTapCount == 0 && PGTestLaunchCount == 0 && PGTestTerminateCount == 0, @"host pipeline must not inject or restart");
}
static PGHostPublicSnapshot *WithBody(PGHostPublicSnapshot *body)
{
    PGHostPublicSnapshot *root = NavigationShell(NO);
    root.children = [root.children arrayByAddingObject:body];
    return root;
}
static PGHostPublicSnapshot *BusinessBody(void)
{
    // Concrete ordinary workflow: a search field, a result control, and article text.
    return WithBody(Snapshot(XCUIElementTypeOther, @"app.content", @"", CGRectMake(0,180,402,600), @[
        Snapshot(XCUIElementTypeTextField, @"app.search", @"Search", CGRectMake(20,200,360,44), nil),
        Snapshot(XCUIElementTypeButton, @"app.result", @"Open result", CGRectMake(20,280,360,64), nil),
        Snapshot(XCUIElementTypeStaticText, @"app.description", @"Useful business content", CGRectMake(20,380,360,80), nil)]));
}
static void NavigationScenarios(NSMutableArray *results)
{
    void (^scenario)(NSString *, void (^)(NSMutableDictionary *)) = ^(NSString *name, void (^verify)(NSMutableDictionary *)) {
        PGResetTestTransport();
        NSMutableDictionary *a = [NSMutableDictionary dictionary];
        NSMutableDictionary *row = [@{@"name": name, @"passed": @NO, @"actual": a} mutableCopy];
        @try { verify(a); Require(PGTestTapCount == 0, @"decision tests must not inject input"); row[@"passed"] = @YES; }
        @catch(NSException *e) { row[@"reason"] = e.reason ?: e.name; }
        [results addObject:row];
    };
    scenario(@"navigation_excluded_other_container_child_cannot_supply_body_or_target", ^(NSMutableDictionary *a) {
        PGHostPublicSnapshot *child=Snapshot(XCUIElementTypeButton,@"fixture.tool.child",@"Open content",CGRectMake(80,300,120,44),nil);
        PGHostPublicSnapshot *container=Snapshot(XCUIElementTypeOther,@"excluded.tool",@"",CGRectMake(60,260,220,160),@[child]);
        PGHostPublicSnapshot *root=NavigationShell(NO); root.children=@[root.children.firstObject,container];
        PGElementExclusion *exclusion=[[PGElementExclusion alloc] initWithNames:@[@"excluded.tool"]];
        PGStepScreen *s=NavigationScreenExcluding(root,@"excluded-other-container",exclusion); a[@"input"]=SnapshotFields(root); a[@"screen"]=NavigationFields(s);
        PGOverlayDecision *d=NavigationObserve(NavigationGate(^{return 100.0;}),s,a,@"decision");
        PGExecutionPolicy *policy=[[PGExecutionPolicy alloc] initWithAllowsRestart:NO]; [policy observeDecision:d scene:@"navigation_transition"];
        a[@"policy_protected"]=@(policy.protectedScene); a[@"ordinary_click_denial"]=JSONValue(Denial(policy,[PGOperate operateFromDictionary:Command(@"CLICK")],s.nodes,NO));
        for(PGElementNode *node in s.nodes) Require(![node.identifier isEqual:@"fixture.tool.child"] && ![node.identifier isEqual:@"excluded.tool"],@"configured excluded Other must suppress its child target even when the container is omitted from flat useful nodes");
        Require([SnapshotField(s.fixtureSnapshot,@"navigationOnly") isEqual:@YES] && ![SnapshotField(s.fixtureSnapshot,@"bodyAvailable") boolValue],@"excluded Other container's child cannot prove business body readiness");
        CheckDecision(d,@"WAIT"); CheckPolicy(d,s,YES,a);
    });
    scenario(@"navigation_excluded_other_container_preserves_raw_platform_marker", ^(NSMutableDictionary *a) {
        PGHostPublicSnapshot *child=Snapshot(XCUIElementTypeButton,@"fixture.tool.child",@"Open content",CGRectMake(80,260,120,44),nil);
        PGHostPublicSnapshot *container=Snapshot(XCUIElementTypeOther,@"excluded.tool",@"",CGRectMake(20,120,270,240),@[PlatformMarker(@""),child]);
        PGHostPublicSnapshot *root=NavigationShell(NO); root.children=@[root.children.firstObject,container];
        PGElementExclusion *exclusion=[[PGElementExclusion alloc] initWithNames:@[@"excluded.tool"]];
        PGStepScreen *s=NavigationScreenExcluding(root,@"excluded-other-platform-marker",exclusion); a[@"input"]=SnapshotFields(root); a[@"screen"]=NavigationFields(s);
        Require(s.outside && s.fixtureSnapshot.outside && [s.activity isEqual:@"Peregrine.SystemPhotosPicker"],@"raw platform marker inside excluded Other must establish outside before exclusion removes descendants");
        for(PGElementNode *node in s.nodes) Require(![node.identifier isEqual:@"PickerOnboardingHeaderViewIcon"] && ![node.identifier isEqual:@"fixture.tool.child"],@"configured Other must still filter its marker and ordinary child from output targets");
        Require([SnapshotField(s.fixtureSnapshot,@"navigationOnly") isEqual:@YES] && ![SnapshotField(s.fixtureSnapshot,@"bodyAvailable") boolValue],@"excluded container descendants cannot supply body evidence even after raw outside detection");
        PGOverlayDecision *d=NavigationObserve(NavigationGate(^{return 100.0;}),s,a,@"decision");
        Require(d.action==PGOverlayActionForeground && [a[@"decision"][@"scene"] isEqual:@"outside"] && ![a[@"decision"][@"calls"] containsObject:@"transition"],@"outside gate must retain priority after excluded container filtering");
        CheckPolicy(d,s,YES,a);
    });
    for(NSNumber *excluded in @[@YES,@NO])
        scenario(excluded.boolValue ? @"navigation_excluded_other_child_outside_parent_frame_stays_excluded" : @"navigation_nonexcluded_other_child_remains_ready", ^(NSMutableDictionary *a) {
            PGHostPublicSnapshot *child=Snapshot(XCUIElementTypeButton,@"fixture.tool.child",@"Open content",CGRectMake(220,400,100,44),nil);
            CGRect parentFrame=excluded.boolValue ? CGRectMake(20,200,50,50) : CGRectMake(200,380,140,100);
            PGHostPublicSnapshot *container=Snapshot(XCUIElementTypeOther,excluded.boolValue ? @"excluded.tool" : @"fixture.normal.other",@"",parentFrame,@[child]);
            if(excluded.boolValue) Require(!CGRectContainsPoint(parentFrame,CGPointMake(CGRectGetMidX(child.frame),CGRectGetMidY(child.frame))),@"descendant exclusion fixture must not rely on center-in-parent cover geometry");
            PGHostPublicSnapshot *root=NavigationShell(NO); root.children=@[root.children.firstObject,container];
            PGElementExclusion *exclusion=[[PGElementExclusion alloc] initWithNames:@[@"excluded.tool"]];
            PGStepScreen *s=NavigationScreenExcluding(root,@"other-ancestor-boundary",exclusion); a[@"input"]=SnapshotFields(root); a[@"screen"]=NavigationFields(s);
            BOOL childPresent=NO; for(PGElementNode *node in s.nodes) if([node.identifier isEqual:@"fixture.tool.child"]) childPresent=YES;
            Require(childPresent==!excluded.boolValue,@"configured ancestor exclusion must remove out-of-frame descendants while a nonexcluded Other preserves its child");
            Require([SnapshotField(s.fixtureSnapshot,@"navigationOnly") isEqual:excluded] && [SnapshotField(s.fixtureSnapshot,@"bodyAvailable") boolValue]==!excluded.boolValue,@"metadata must agree with ancestor exclusion, independent of whether the Other container is a useful target type");
            PGOverlayDecision *d=NavigationObserve(NavigationGate(^{return 100.0;}),s,a,@"decision");
            CheckDecision(d,excluded.boolValue ? @"WAIT" : nil); CheckPolicy(d,s,excluded.boolValue,a);
        });
    for(NSNumber *type in @[@(XCUIElementTypeImage),@(XCUIElementTypeButton)])
        scenario(type.integerValue==XCUIElementTypeImage ? @"navigation_excluded_floating_image_cannot_supply_body" : @"navigation_excluded_floating_button_cannot_supply_body", ^(NSMutableDictionary *a) {
            PGHostPublicSnapshot *root=WithBody(Snapshot(type.integerValue,@"fixture.ignored",@"Floating control",CGRectMake(330,360,40,40),nil));
            PGElementExclusion *exclusion=[[PGElementExclusion alloc] initWithNames:@[@"fixture.ignored"]];
            PGStepScreen *s=NavigationScreenExcluding(root,@"excluded-floating-body",exclusion); a[@"input"]=SnapshotFields(root); a[@"screen"]=NavigationFields(s);
            PGOverlayDecision *d=NavigationObserve(NavigationGate(^{return 100.0;}),s,a,@"decision");
            PGExecutionPolicy *policy=[[PGExecutionPolicy alloc] initWithAllowsRestart:NO]; [policy observeDecision:d scene:@"navigation_transition"];
            a[@"policy_protected"]=@(policy.protectedScene);
            a[@"ordinary_click_denial"]=JSONValue(Denial(policy,[PGOperate operateFromDictionary:Command(@"CLICK")],s.nodes,NO));
            for(PGElementNode *node in s.nodes) Require(![node.identifier isEqual:@"fixture.ignored"],@"fixture must execute real exclusion, not leave the ignored body actionable");
            Require([SnapshotField(s.fixtureSnapshot,@"navigationOnly") isEqual:@YES] && ![SnapshotField(s.fixtureSnapshot,@"bodyAvailable") boolValue],@"excluded-only body must not prove readiness; metadata must reflect the filtered evidence");
            CheckDecision(d,@"WAIT"); CheckPolicy(d,s,YES,a);
        });
    for(NSNumber *covered in @[@YES,@NO])
        scenario(covered.boolValue ? @"navigation_excluded_cover_center_cannot_supply_body" : @"navigation_exclusion_uncovered_body_remains_ready", ^(NSMutableDictionary *a) {
            PGHostPublicSnapshot *button=Snapshot(XCUIElementTypeButton,@"fixture.body",@"Open content",CGRectMake(80,300,120,44),nil);
            PGHostPublicSnapshot *cover=Snapshot(XCUIElementTypeImage,@"fixture.ignored",@"Floating control",CGRectMake(covered.boolValue ? 120 : 300,300,44,44),nil);
            PGHostPublicSnapshot *root=WithBody(button); root.children=[root.children arrayByAddingObject:cover];
            PGElementExclusion *exclusion=[[PGElementExclusion alloc] initWithNames:@[@"fixture.ignored"]];
            PGStepScreen *s=NavigationScreenExcluding(root,@"body-center-cover",exclusion); a[@"input"]=SnapshotFields(root); a[@"screen"]=NavigationFields(s);
            PGOverlayDecision *d=NavigationObserve(NavigationGate(^{return 100.0;}),s,a,@"decision");
            BOOL hasBody=NO; for(PGElementNode *node in s.nodes) {
                if([node.identifier isEqual:@"fixture.body"]) hasBody=YES;
                Require(![node.identifier isEqual:@"fixture.ignored"],@"excluded cover cannot remain an action target");
            }
            Require(hasBody==!covered.boolValue,@"real exclusion must remove only the center-covered body control");
            Require([SnapshotField(s.fixtureSnapshot,@"navigationOnly") isEqual:covered] && [SnapshotField(s.fixtureSnapshot,@"bodyAvailable") boolValue]==!covered.boolValue,@"body readiness must agree with exclusion of the covered center");
            CheckDecision(d,covered.boolValue ? @"WAIT" : nil); CheckPolicy(d,s,covered.boolValue,a);
        });
    scenario(@"navigation_excluded_platform_marker_preserves_outside", ^(NSMutableDictionary *a) {
        PGHostPublicSnapshot *root=WithBody(PlatformMarker(@""));
        PGElementExclusion *exclusion=[[PGElementExclusion alloc] initWithNames:@[@"PickerOnboardingHeaderViewIcon"]];
        PGStepScreen *s=NavigationScreenExcluding(root,@"excluded-platform-marker",exclusion); a[@"input"]=SnapshotFields(root); a[@"screen"]=NavigationFields(s);
        for(PGElementNode *node in s.nodes) Require(![node.identifier isEqual:@"PickerOnboardingHeaderViewIcon"],@"marker fixture must really be removed by exclusion");
        Require(s.outside && s.fixtureSnapshot.outside && [s.activity isEqual:@"Peregrine.SystemPhotosPicker"],@"exclusion must not erase platform ownership established before filtering");
        PGOverlayDecision *d=NavigationObserve(NavigationGate(^{return 100.0;}),s,a,@"decision");
        Require(d.action==PGOverlayActionForeground && [a[@"decision"][@"scene"] isEqual:@"outside"] && ![a[@"decision"][@"calls"] containsObject:@"transition"],@"already-established outside protection must retain priority after marker removal");
        CheckPolicy(d,s,YES,a);
    });
    scenario(@"navigation_exclusion_late_cover_filters_body_before_cap", ^(NSMutableDictionary *a) {
        PGHostPublicSnapshot *root=NavigationShell(NO), *bar=root.children.firstObject;
        NSMutableArray *controls=[NSMutableArray array];
        // Long navigation labels avoid accidentally constructing a word-bank
        // form, which must correctly preempt the transition gate.
        for(NSUInteger i=0;i<205;i++) [controls addObject:Snapshot(XCUIElementTypeButton,@"",@"Navigation action for the capacity fixture",CGRectMake(20,66,36,36),nil)];
        bar.children=controls;
        PGHostPublicSnapshot *body=Snapshot(XCUIElementTypeButton,@"fixture.body",@"Open content",CGRectMake(80,300,120,44),nil);
        PGHostPublicSnapshot *cover=Snapshot(XCUIElementTypeImage,@"fixture.ignored",@"Floating control",CGRectMake(120,300,44,44),nil);
        // Body is inside the first 200 output candidates. Its covering marker
        // comes after 205 navigation controls and would be lost by an early cap.
        root.children=@[body,bar,cover]; a[@"input"]=SnapshotFields(root);
        PGElementExclusion *exclusion=[[PGElementExclusion alloc] initWithNames:@[@"fixture.ignored"]];
        PGStepScreen *s=NavigationScreenExcluding(root,@"late-exclusion-cover",exclusion); a[@"screen"]=NavigationFields(s);
        Require(s.nodes.count==200,@"fixture must still exercise the existing output cap");
        for(PGElementNode *node in s.nodes) Require(![node.identifier isEqual:@"fixture.body"] && ![node.identifier isEqual:@"fixture.ignored"],@"complete covers must filter both output and structural evidence before cap200");
        Require([SnapshotField(s.fixtureSnapshot,@"navigationOnly") isEqual:@YES] && ![SnapshotField(s.fixtureSnapshot,@"bodyAvailable") boolValue],@"late cover must prevent a capped/covered control from proving body readiness");
        PGOverlayDecision *d=NavigationObserve(NavigationGate(^{return 100.0;}),s,a,@"decision"); CheckDecision(d,@"WAIT"); CheckPolicy(d,s,YES,a);
    });
    scenario(@"navigation_exclusion_retains_uncovered_fullscreen_scroll_evidence", ^(NSMutableDictionary *a) {
        PGHostPublicSnapshot *scroll=Snapshot(XCUIElementTypeScrollView,@"fixture.article",@"",CGRectMake(0,0,402,874),
            @[Snapshot(XCUIElementTypeStaticText,@"fixture.article.text",@"A complete scroll article",CGRectMake(20,200,360,600),nil)]);
        PGHostPublicSnapshot *root=WithBody(scroll);
        root.children=[root.children arrayByAddingObject:Snapshot(XCUIElementTypeImage,@"fixture.ignored",@"Floating control",CGRectMake(330,360,40,40),nil)];
        PGElementExclusion *exclusion=[[PGElementExclusion alloc] initWithNames:@[@"fixture.ignored"]];
        PGStepScreen *s=NavigationScreenExcluding(root,@"excluded-float-scroll-body",exclusion); a[@"input"]=SnapshotFields(root); a[@"screen"]=NavigationFields(s);
        for(PGElementNode *node in s.nodes) Require(![node.type isEqual:@"ScrollView"] && ![node.identifier isEqual:@"fixture.ignored"],@"full-screen scroll must remain structurally useful while omitted from flat targets; ignored float must be removed");
        Require([SnapshotField(s.fixtureSnapshot,@"navigationOnly") isEqual:@NO] && [SnapshotField(s.fixtureSnapshot,@"bodyAvailable") boolValue],@"enabled exclusion must preserve uncovered full-screen scroll evidence");
        PGOverlayDecision *d=NavigationObserve(NavigationGate(^{return 100.0;}),s,a,@"decision"); CheckDecision(d,nil); CheckPolicy(d,s,NO,a);
    });
    for(NSNumber *excluded in @[@YES,@NO])
        scenario(excluded.boolValue ? @"navigation_configured_fullscreen_scroll_descendant_cannot_release_hold" : @"navigation_unexcluded_fullscreen_scroll_descendant_releases_hold", ^(NSMutableDictionary *a) {
            __block NSTimeInterval now=100; id gate=NavigationGate(^{return now;});
            PGStepScreen *s=NavigationScreen(NavigationShell(NO),@"before-scroll-exclusion");
            CheckDecision(NavigationObserve(gate,s,a,@"initial_shell_hold"),@"WAIT");
            PGHostPublicSnapshot *scroll=Snapshot(XCUIElementTypeScrollView,excluded.boolValue ? @"fixture.ignored" : @"fixture.scroll",@"",CGRectMake(0,0,402,874),
                @[Snapshot(XCUIElementTypeButton,@"fixture.scroll.child",@"Open article",CGRectMake(80,300,120,44),nil)]);
            PGHostPublicSnapshot *root=WithBody(scroll); a[@"input"]=SnapshotFields(root);
            PGElementExclusion *exclusion=[[PGElementExclusion alloc] initWithNames:@[@"fixture.ignored"]];
            now=101; s=NavigationScreenExcluding(root,@"scroll-exclusion-current",exclusion); a[@"screen"]=NavigationFields(s);
            BOOL childPresent=NO;
            for(PGElementNode *node in s.nodes) {
                Require(![node.type isEqual:@"ScrollView"],@"full-screen container remains omitted from flat targets");
                if([node.identifier isEqual:@"fixture.scroll.child"]) childPresent=YES;
            }
            Require(childPresent==!excluded.boolValue,@"a configured excluded full-screen structure must cover its descendant even though the container was never an output target");
            Require([SnapshotField(s.fixtureSnapshot,@"bodyAvailable") boolValue]==!excluded.boolValue,@"excluded structural scroll and its covered child cannot establish body readiness");
            PGOverlayDecision *d=NavigationObserve(gate,s,a,@"after_scroll_filtering");
            CheckDecision(d,excluded.boolValue ? @"WAIT" : nil); CheckPolicy(d,s,excluded.boolValue,a);
            if(excluded.boolValue) {
                // Full-screen cover also removes navigation controls. Its
                // absent navigation is not fresh body evidence to clear a hold.
                now=104; s=NavigationScreenExcluding(root,@"scroll-exclusion-later",exclusion);
                d=NavigationObserve(gate,s,a,@"excluded_scroll_still_held"); CheckDecision(d,@"WAIT"); CheckPolicy(d,s,YES,a);
            }
        });
    scenario(@"navigation_exclusion_nil_and_empty_preserve_legacy_overloads", ^(NSMutableDictionary *a) {
        PGSnapshotApplication *app=[PGSnapshotApplication new]; app.root=BusinessBody();
        NSString *legacyPage=nil; BOOL legacyOutside=NO,legacyNav=YES,legacyBody=NO;
        NSArray *legacy=[PGSnapshotTree nodesFromApplication:app pageName:&legacyPage outsideApp:&legacyOutside navigationOnly:&legacyNav bodyAvailable:&legacyBody];
        NSMutableArray *legacyFields=[NSMutableArray array]; for(PGElementNode *node in legacy) [legacyFields addObject:NodeFields(node)]; a[@"legacy_nodes"]=legacyFields;
        Require([PGSnapshotTree respondsToSelector:@selector(nodesFromApplication:pageName:outsideApp:navigationOnly:bodyAvailable:exclusion:)],@"production exclusion overload is required for structure-aware filtering");
        NSMutableArray *comparisons=[NSMutableArray array]; a[@"new_overloads"]=comparisons;
        for(id option in @[NSNull.null,[[PGElementExclusion alloc] initWithNames:@[]]]) {
            NSString *page=nil; BOOL outside=YES,nav=YES,body=NO;
            NSArray *nodes=[PGSnapshotTree nodesFromApplication:app pageName:&page outsideApp:&outside navigationOnly:&nav bodyAvailable:&body exclusion:option==NSNull.null ? nil : option];
            NSMutableArray *fields=[NSMutableArray array]; for(PGElementNode *node in nodes) [fields addObject:NodeFields(node)];
            [comparisons addObject:@{@"nodes":fields,@"page":JSONValue(page),@"outside":@(outside),@"navigationOnly":@(nav),@"bodyAvailable":@(body)}];
            Require([fields isEqual:legacyFields] && [page isEqual:legacyPage] && outside==legacyOutside && nav==legacyNav && body==legacyBody,@"nil and empty exclusion must preserve old node/page/outside/structure behavior");
        }
        Require(app.reads==3,@"each old/new overload must use exactly one public snapshot read");
    });
    // Each row exercises the real converter's unflattened public tree. These
    // assertions are independent of the gate and prevent node-cap false holds.
    NSArray *bodyTypes = @[@(XCUIElementTypeButton), @(XCUIElementTypeTextField), @(XCUIElementTypeSlider),
        @(XCUIElementTypeImage), @(XCUIElementTypeIcon), @(XCUIElementTypeScrollView), @(XCUIElementTypeTable), @(XCUIElementTypeCollectionView)];
    NSArray *bodyNames = @[@"button", @"text_entry", @"slider", @"image", @"icon", @"scroll", @"table", @"collection"];
    for(NSUInteger i = 0; i < bodyTypes.count; i++)
        scenario([@"navigation_structure_body_" stringByAppendingString:bodyNames[i]], ^(NSMutableDictionary *a) {
            PGHostPublicSnapshot *root = WithBody(Snapshot([bodyTypes[i] integerValue], @"app.body", @"Content", CGRectMake(20,220,340,420), nil));
            PGStepScreen *s = NavigationScreen(root, @"body-evidence"); a[@"input"] = SnapshotFields(root); a[@"screen"] = NavigationFields(s);
            Require([SnapshotField(s.fixtureSnapshot, @"navigationOnly") isEqual:@NO], @"raw body action evidence must disqualify navigation shell");
            Require([SnapshotField(s.fixtureSnapshot, @"bodyAvailable") boolValue], @"bodyAvailable must include images, icons and scroll-only content");
        });
    for(NSString *variant in @[@"header_button_outside_navigation", @"multiple_navigation_bars", @"no_navigation", @"empty_navigation", @"offscreen_navigation", @"tiny_navigation", @"fullscreen_navigation", @"offscreen_body", @"text_only", @"late_body_after_cap"])
        scenario([@"navigation_structure_" stringByAppendingString:variant], ^(NSMutableDictionary *a) {
            PGHostPublicSnapshot *root = NavigationShell(NO);
            PGHostPublicSnapshot *bar = root.children.firstObject;
            BOOL shell = NO, body = NO;
            if([variant isEqual:@"header_button_outside_navigation"]) { root.children=[root.children arrayByAddingObject:Snapshot(XCUIElementTypeButton,@"body.sibling",@"Open content",CGRectMake(20,66,36,36),nil)]; shell=YES; }
            if([variant isEqual:@"multiple_navigation_bars"]) { root.children=[root.children arrayByAddingObject:Snapshot(XCUIElementTypeNavigationBar,@"",@"Secondary",CGRectMake(0,160,402,44),@[])]; shell=YES; }
            if([variant isEqual:@"no_navigation"]) { root.children = @[Button(@"Open result")]; body = YES; }
            if([variant isEqual:@"empty_navigation"]) bar.children = @[];
            if([variant isEqual:@"offscreen_navigation"]) bar.frame = CGRectMake(500,44,402,116);
            if([variant isEqual:@"tiny_navigation"]) bar.frame = CGRectMake(0,44,7,7);
            if([variant isEqual:@"fullscreen_navigation"]) bar.frame = root.frame;
            if([variant isEqual:@"offscreen_body"]) { root.children = [root.children arrayByAddingObject:Snapshot(XCUIElementTypeButton, @"outside.frame", @"Offscreen", CGRectMake(500,300,40,40), nil)]; shell = YES; }
            if([variant isEqual:@"text_only"]) { root.children = [root.children arrayByAddingObject:Snapshot(XCUIElementTypeStaticText, @"app.article", @"A finished article without a scroll container", CGRectMake(20,200,360,400), nil)]; shell = YES; }
            if([variant isEqual:@"late_body_after_cap"])
            {
                NSMutableArray *navControls = [NSMutableArray array];
                for(NSUInteger j=0; j<205; j++) [navControls addObject:Snapshot(XCUIElementTypeButton, @"", @"Nav item", CGRectMake(20,66,36,36), nil)];
                bar.children = navControls;
                root.children = [root.children arrayByAddingObject:Snapshot(XCUIElementTypeImage, @"late.body", @"Content", CGRectMake(20,300,100,100), nil)]; body = YES;
            }
            PGStepScreen *s = NavigationScreen(root, @"structural-variant"); a[@"input"] = SnapshotFields(root); a[@"screen"] = NavigationFields(s);
            Require([SnapshotField(s.fixtureSnapshot, @"navigationOnly") isEqual:@(shell)], @"navigation shell requires a retained bar, a subtree action, and no retained body action");
            // Invalid navigation parent geometry is not a claim about its
            // descendants' visibility. Do not assert body classification there.
            if([@[@"no_navigation", @"offscreen_body", @"text_only", @"late_body_after_cap", @"empty_navigation"] containsObject:variant])
                Require([SnapshotField(s.fixtureSnapshot, @"bodyAvailable") boolValue] == body, @"body evidence lost or fabricated");
            if([variant isEqual:@"late_body_after_cap"]) Require(s.nodes.count == 200, @"fixture must exercise pruning after raw body evidence");
            if([variant isEqual:@"text_only"]) a[@"known_limit"] = @"noninteractive text-only page without scroll may be conservatively held; static text is not action readiness";
        });
    scenario(@"navigation_tabs_close_outside_bar_remains_unknown", ^(NSMutableDictionary *a) {
        PGHostPublicSnapshot *root=NavigationShell(YES); a[@"input"]=SnapshotFields(root);
        PGHostPublicSnapshot *bar=root.children.firstObject, *close=root.children.lastObject;
        Require(bar.elementType==XCUIElementTypeNavigationBar && ![bar.children containsObject:close] && close.frame.origin.y>=CGRectGetMaxY(bar.frame), @"fixture close must be a body/header sibling below actual bar geometry");
        PGStepScreen *s=NavigationScreen(root,@"header-close"); a[@"screen"]=NavigationFields(s);
        Require([SnapshotField(s.fixtureSnapshot,@"navigationOnly") isEqual:@YES] && ![SnapshotField(s.fixtureSnapshot,@"bodyAvailable") boolValue], @"top-band close must not establish business body readiness");
        PGOverlayDecision *d=NavigationObserve(NavigationGate(^{return 100.0;}),s,a,@"decision"); CheckDecision(d,@"WAIT"); CheckPolicy(d,s,YES,a);
        a[@"known_limit"]=@"A non-scroll page with only top-band Button/Link actions may be conservatively held; this is a geometry rule, not a photo classifier.";
    });
    for(NSNumber *type in @[@(XCUIElementTypeButton),@(XCUIElementTypeLink),@(XCUIElementTypeTextField),@(XCUIElementTypeSearchField),@(XCUIElementTypeScrollView),@(XCUIElementTypeImage),@(XCUIElementTypeIcon)])
        scenario([NSString stringWithFormat:@"navigation_structure_top_band_type_%@",type], ^(NSMutableDictionary *a) {
            BOOL actionableBody=type.integerValue!=XCUIElementTypeButton && type.integerValue!=XCUIElementTypeLink;
            PGHostPublicSnapshot *root=WithBody(Snapshot(type.integerValue,@"top.header",@"Header control",CGRectMake(40,132,140,30),nil));
            PGStepScreen *s=NavigationScreen(root,@"top-band"); a[@"input"]=SnapshotFields(root); a[@"screen"]=NavigationFields(s);
            Require([SnapshotField(s.fixtureSnapshot,@"navigationOnly") isEqual:@(!actionableBody)] && [SnapshotField(s.fixtureSnapshot,@"bodyAvailable") boolValue]==actionableBody, @"top-band generic buttons/links are uncertain; fields, scrolling, images and icons remain body evidence");
        });
    scenario(@"navigation_fullscreen_scroll_body_survives_flat_node_pruning", ^(NSMutableDictionary *a) {
        PGHostPublicSnapshot *article=Snapshot(XCUIElementTypeScrollView,@"app.article.fullscreen",@"",CGRectMake(0,0,402,874),
            @[Snapshot(XCUIElementTypeStaticText,@"app.article.body",@"A complete long article in a full-screen scroll container",CGRectMake(20,200,360,600),nil)]);
        PGHostPublicSnapshot *root=WithBody(article); a[@"input"]=SnapshotFields(root);
        PGStepScreen *s=NavigationScreen(root,@"fullscreen-scroll"); a[@"screen"]=NavigationFields(s);
        PGOverlayDecision *d=NavigationObserve(NavigationGate(^{return 100.0;}),s,a,@"decision");
        for(PGElementNode *node in s.nodes) Require(![node.type isEqual:@"ScrollView"], @"fixture must exercise unchanged >92 percent flat-node pruning");
        Require([SnapshotField(s.fixtureSnapshot,@"bodyAvailable") boolValue] && [SnapshotField(s.fixtureSnapshot,@"navigationOnly") isEqual:@NO], @"geometrically visible full-screen scroll must retain raw body evidence before flat-node pruning");
        CheckDecision(d,nil); CheckPolicy(d,s,NO,a);
    });
    scenario(@"navigation_legacy_and_navigation_only_overloads_compatible", ^(NSMutableDictionary *a) {
        PGSnapshotApplication *app = [PGSnapshotApplication new]; app.root = BusinessBody();
        NSString *oldPage=nil, *navPage=nil, *fullPage=nil; BOOL oldOutside=NO, navOutside=NO, fullOutside=NO, nav=YES, fullNav=YES, body=NO;
        NSArray *old = [PGSnapshotTree nodesFromApplication:app pageName:&oldPage outsideApp:&oldOutside];
        Require([PGSnapshotTree respondsToSelector:@selector(nodesFromApplication:pageName:outsideApp:navigationOnly:)], @"navigation overload missing");
        NSArray *middle = [PGSnapshotTree nodesFromApplication:app pageName:&navPage outsideApp:&navOutside navigationOnly:&nav];
        Require([PGSnapshotTree respondsToSelector:@selector(nodesFromApplication:pageName:outsideApp:navigationOnly:bodyAvailable:)], @"body evidence overload missing");
        NSArray *full = [PGSnapshotTree nodesFromApplication:app pageName:&fullPage outsideApp:&fullOutside navigationOnly:&fullNav bodyAvailable:&body];
        NSMutableArray *converted = [NSMutableArray array];
        for(NSArray *nodes in @[old,middle,full]) { NSMutableArray *fields=[NSMutableArray array]; for(PGElementNode *n in nodes) [fields addObject:NodeFields(n)]; [converted addObject:fields]; }
        a[@"converted"] = converted; a[@"snapshot_reads"] = @(app.reads);
        Require([converted[0] isEqual:converted[1]] && [converted[1] isEqual:converted[2]] && [oldPage isEqual:navPage] && [navPage isEqual:fullPage] && oldOutside==navOutside && navOutside==fullOutside, @"legacy overload must preserve node/page/outside output");
        Require(!nav && !fullNav && body && app.reads==3, @"each overload should read exactly once and share structure semantics");
    });
    scenario(@"navigation_wait_policy_blocks_ordinary_remote_case", ^(NSMutableDictionary *a) {
        PGStepScreen *s = NavigationScreen(NavigationShell(YES), @"permissions");
        PGOverlayDecision *d = NavigationObserve(NavigationGate(^{return 100.0;}), s, a, @"decision");
        CheckDecision(d, @"WAIT"); CheckPolicy(d, s, YES, a);
        Require([a[@"decision"][@"calls"] isEqual:@[@"outside",@"overlay",@"image",@"transition"]], @"transition must run after all known gates");
    });
    scenario(@"navigation_three_second_back_is_exact_coordinate_only_permit", ^(NSMutableDictionary *a) {
        __block NSTimeInterval now=100; id gate=NavigationGate(^{return now;});
        PGStepScreen *s=NavigationScreen(NavigationShell(NO), @"before-deadline");
        CheckDecision(NavigationObserve(gate,s,a,@"initial"),@"WAIT");
        now=102.999; s=NavigationScreen(NavigationShell(NO), @"just-before");
        CheckDecision(NavigationObserve(gate,s,a,@"before_three_seconds"),@"WAIT");
        now=103; s=NavigationScreen(NavigationShell(NO), @"at-deadline");
        PGOverlayDecision *d=NavigationObserve(gate,s,a,@"at_three_seconds"); CheckDecision(d,@"BACK");
        PGExecutionPolicy *p=[[PGExecutionPolicy alloc] initWithAllowsRestart:NO];
        PGOperate *back=d.operate;
        [p holdForScene:@"navigation_transition"]; a[@"before_permit"]=JSONValue(Denial(p,back,s.nodes,NO));
        Require([a[@"before_permit"] isEqual:@"protected_scene"], @"BACK must not self-authorize");
        [p observeDecision:d scene:@"navigation_transition"];
        a[@"after_permit"]=JSONValue(Denial(p,back,s.nodes,NO)); a[@"element_resolution"]=JSONValue(Denial(p,back,s.nodes,YES));
        Require(a[@"after_permit"]==NSNull.null && [a[@"element_resolution"] isEqual:@"protected_element_resolution"], @"dedicated BACK is coordinate-only");
        Require(back.queryIdentifier.length==0 && back.queryText.length==0, @"BACK cannot resolve content elements");
        PGOperate *copy=[PGOperate operateFromDictionary:back.dictionary]; a[@"copied_back"]=JSONValue(Denial(p,copy,s.nodes,NO));
        Require([a[@"copied_back"] isEqual:@"protected_scene"], @"copied/remote BACK cannot borrow dedicated permit");
        PGElementRect original=back.rect; back.rect=(PGElementRect){60,300,1,1}; a[@"mutated_back"]=JSONValue(Denial(p,back,s.nodes,NO)); back.rect=original;
        Require([a[@"mutated_back"] isEqual:@"protected_scene"], @"changed BACK cannot borrow sealed permit");
        back.queryIdentifier=@"app.result"; a[@"queried_back"]=JSONValue(Denial(p,back,s.nodes,NO)); back.queryIdentifier=nil;
        Require(a[@"queried_back"]!=NSNull.null, @"query mutation must revoke coordinate-only permit");
        [p finishOperate:back]; a[@"consumed_back"]=JSONValue(Denial(p,back,s.nodes,NO));
        Require([a[@"consumed_back"] isEqual:@"protected_scene"], @"dedicated permit is single-use");
        CheckPolicy(d,s,YES,a);
    });
    scenario(@"navigation_frequent_observations_cannot_back_before_three_seconds", ^(NSMutableDictionary *a) {
        __block NSTimeInterval now=100; id gate=NavigationGate(^{return now;});
        for(NSUInteger i=0;i<12;i++) {
            now=100+i*0.1; PGStepScreen *s=NavigationScreen(NavigationShell(NO),[NSString stringWithFormat:@"burst-%lu",(unsigned long)i]);
            CheckDecision(NavigationObserve(gate,s,a,[NSString stringWithFormat:@"observation_%lu",(unsigned long)i]),@"WAIT");
        }
    });
    scenario(@"navigation_same_observation_cannot_create_back_at_timeout", ^(NSMutableDictionary *a) {
        __block NSTimeInterval now=100; id gate=NavigationGate(^{return now;});
        PGStepScreen *s=NavigationScreen(NavigationShell(NO),@"same"); CheckDecision(NavigationObserve(gate,s,a,@"initial"),@"WAIT");
        now=103; CheckDecision(NavigationObserve(gate,s,a,@"repeat_at_deadline"),@"WAIT");
        s=NavigationScreen(NavigationShell(NO),@"fresh"); CheckDecision(NavigationObserve(gate,s,a,@"fresh_after_deadline"),@"BACK");
    });
    scenario(@"navigation_same_observation_title_and_fingerprint_never_refresh_back_budget", ^(NSMutableDictionary *a) {
        __block NSTimeInterval now=100; id gate=NavigationGate(^{return now;});
        PGStepScreen *s=NavigationScreen(NavigationShell(NO),@"first"); CheckDecision(NavigationObserve(gate,s,a,@"initial"),@"WAIT");
        now=103; s=NavigationScreen(NavigationShell(YES),@"back-observation"); s.fingerprint++;
        CheckDecision(NavigationObserve(gate,s,a,@"renamed_at_deadline"),@"BACK");
        now=104; CheckDecision(NavigationObserve(gate,s,a,@"repeat_same_observation"),@"WAIT");
        now=1000; s=NavigationScreen(NavigationShell(NO),@"later"); s.fingerprint+=2;
        PGOverlayDecision *d=NavigationObserve(gate,s,a,@"long_timeout_new_title"); CheckDecision(d,@"WAIT"); CheckPolicy(d,s,YES,a);
    });
    scenario(@"navigation_empty_no_nav_frame_does_not_clear_hold_or_budget", ^(NSMutableDictionary *a) {
        __block NSTimeInterval now=100; id gate=NavigationGate(^{return now;});
        PGStepScreen *s=NavigationScreen(NavigationShell(NO),@"shell"); CheckDecision(NavigationObserve(gate,s,a,@"initial"),@"WAIT");
        now=101; s=NavigationScreen(Root(@[]),@"empty"); CheckDecision(NavigationObserve(gate,s,a,@"empty_during_hold"),@"WAIT");
        now=103; s=NavigationScreen(NavigationShell(YES),@"renamed-shell"); CheckDecision(NavigationObserve(gate,s,a,@"back_at_original_deadline"),@"BACK");
        now=104; s=NavigationScreen(Root(@[]),@"empty-after-back"); CheckDecision(NavigationObserve(gate,s,a,@"empty_after_back"),@"WAIT");
        now=110; s=NavigationScreen(NavigationShell(NO),@"shell-after-empty"); PGOverlayDecision *d=NavigationObserve(gate,s,a,@"no_second_back"); CheckDecision(d,@"WAIT"); CheckPolicy(d,s,YES,a);
    });
    for(NSString *variant in @[@"business", @"scroll_article", @"initial_empty", @"stub"])
        scenario([@"navigation_pass_" stringByAppendingString:variant], ^(NSMutableDictionary *a) {
            PGHostPublicSnapshot *root = BusinessBody();
            if([variant isEqual:@"scroll_article"]) root=WithBody(Snapshot(XCUIElementTypeScrollView,@"app.article",@"",CGRectMake(0,180,402,600),@[Snapshot(XCUIElementTypeStaticText,@"",@"A complete normal article",CGRectMake(20,220,360,300),nil)]));
            if([variant isEqual:@"initial_empty"]) root=Root(@[]);
            if([variant isEqual:@"stub"]) root=NavigationShell(YES);
            PGStepScreen *s=NavigationScreen(root,@"ordinary"); if([variant isEqual:@"stub"]) s.source=@"stub";
            a[@"input"]=SnapshotFields(root);
            PGOverlayDecision *d=NavigationObserve(NavigationGate(^{return 100.0;}),s,a,@"decision");
            CheckDecision(d,nil); CheckPolicy(d,s,NO,a);
            if([variant isEqual:@"stub"]) Require(s.fixtureSnapshotCalls==0, @"stub must bypass public snapshot rule and acquisition");
        });
    scenario(@"navigation_text_only_article_conservative_limit", ^(NSMutableDictionary *a) {
        PGHostPublicSnapshot *root=WithBody(Snapshot(XCUIElementTypeStaticText,@"app.article",@"A complete article without scroll",CGRectMake(20,220,360,400),nil));
        PGStepScreen *s=NavigationScreen(root,@"text-only");
        PGOverlayDecision *d=NavigationObserve(NavigationGate(^{return 100.0;}),s,a,@"decision"); CheckDecision(d,@"WAIT"); CheckPolicy(d,s,YES,a);
        a[@"known_limit"]=@"Finished noninteractive text-only body without scroll remains conservatively protected; no loading-word heuristic is used.";
    });
    for(NSString *source in @[@"corrected",@"screenshot"])
        scenario([@"navigation_public_structure_source_" stringByAppendingString:source], ^(NSMutableDictionary *a) {
            PGStepScreen *s=NavigationScreen(NavigationShell(YES),@"public-source"); s.source=source;
            PGOverlayDecision *d=NavigationObserve(NavigationGate(^{return 100.0;}),s,a,@"decision"); CheckDecision(d,@"WAIT"); CheckPolicy(d,s,YES,a);
        });
    scenario(@"navigation_stale_body_cannot_clear_hold_or_refresh_budget", ^(NSMutableDictionary *a) {
        __block NSTimeInterval now=100; id gate=NavigationGate(^{return now;});
        PGStepScreen *s=NavigationScreen(NavigationShell(NO),@"start"); CheckDecision(NavigationObserve(gate,s,a,@"initial"),@"WAIT");
        now=101; s=NavigationScreen(BusinessBody(),@"current"); [s.fixtureSnapshot setValue:@"previous" forKey:@"sourceObservationID"];
        CheckDecision(NavigationObserve(gate,s,a,@"stale_body"),@"WAIT");
        now=103; s=NavigationScreen(NavigationShell(YES),@"fresh-shell"); CheckDecision(NavigationObserve(gate,s,a,@"original_deadline"),@"BACK");
    });
    scenario(@"navigation_unknown_slow_image_hold_cannot_enable_second_back", ^(NSMutableDictionary *a) {
        __block NSTimeInterval now=100; id gate=NavigationGate(^{return now;});
        PGStepScreen *s=NavigationScreen(NavigationShell(NO),@"before-image-shell");
        CheckDecision(NavigationObserve(gate,s,a,@"initial_shell"),@"WAIT");
        now=103; s=NavigationScreen(NavigationShell(NO),@"before-image-back");
        CheckDecision(NavigationObserve(gate,s,a,@"first_back"),@"BACK");
        now=103.5; s=NavigationScreen(NavigationShell(NO),@"slow-image-observation");
        s.source=@"screenshot"; s.usePoints=NO; s.fixtureSnapshot.elapsedMillis=1601;
        PGOverlayDecision *unknown=NavigationObserve(gate,s,a,@"unknown_image_takeover");
        // ImageGate represents a passive safety wait as an empty operation.
        // Preserve that production contract; the regression is budget reset.
        Require(unknown.action==PGOverlayActionOperate && (unknown.operate.act.length==0 || [unknown.operate.act isEqual:@"WAIT"]), @"slow image snapshot must return a protected passive wait");
        Require([a[@"unknown_image_takeover"][@"scene"] isEqual:@"image"] && unknown.outcomeScene==nil && s.fixtureSnapshotCalls>0,
            @"fixture must execute production ImageGate's >1500ms snapshot WAIT with no known scene evidence");
        CheckPolicy(unknown,s,YES,a);
        now=104; s=NavigationScreen(NavigationShell(NO),@"same-shell-new-generation");
        CheckDecision(NavigationObserve(gate,s,a,@"same_shell_after_unknown_wait"),@"WAIT");
        now=107.001; s=NavigationScreen(NavigationShell(NO),@"same-shell-after-another-three-seconds");
        PGOverlayDecision *d=NavigationObserve(gate,s,a,@"same_shell_must_not_back_again");
        CheckDecision(d,@"WAIT"); CheckPolicy(d,s,YES,a);
    });
    // Decision API contract: explicit expected results, no host implementation
    // of its evidence predicate. Real gates produce all but the None+outcome
    // protocol edge case; API selection alone uses respondsToSelector.
    NSArray *handoffCases=@[
        @{@"name":@"known_image",@"scene":@"image",@"interrupts":@YES},
        @{@"name":@"known_overlay",@"scene":@"overlay",@"interrupts":@YES},
        @{@"name":@"known_outside",@"scene":@"outside",@"interrupts":@YES},
        @{@"name":@"unknown_image",@"scene":@"image",@"interrupts":@NO},
        @{@"name":@"unknown_overlay",@"scene":@"overlay",@"interrupts":@NO},
        @{@"name":@"none_outside",@"scene":@"outside",@"interrupts":@NO},
        @{@"name":@"none_with_known_outcome",@"scene":@"image",@"interrupts":@NO}];
    for(NSDictionary *handoffCase in handoffCases)
        scenario([@"navigation_decision_handoff_" stringByAppendingString:handoffCase[@"name"]], ^(NSMutableDictionary *a) {
            __block NSTimeInterval now=100; id gate=NavigationGate(^{return now;});
            PGStepScreen *s=NavigationScreen(NavigationShell(NO),@"handoff-first-shell");
            CheckDecision(NavigationObserve(gate,s,a,@"initial_shell"),@"WAIT");
            now=103; s=NavigationScreen(NavigationShell(NO),@"handoff-first-back");
            CheckDecision(NavigationObserve(gate,s,a,@"first_back"),@"BACK");
            NSString *kind=handoffCase[@"name"], *scene=handoffCase[@"scene"];
            PGOverlayDecision *decision=nil;
            PGSnapshotApplication *application=[PGSnapshotApplication new]; application.throwsOnRead=YES;
            if([kind isEqual:@"known_image"])
            {
                s=NavigationScreen(WithBody(Snapshot(XCUIElementTypeImage,@"app.preview",@"Photo preview",CGRectMake(0,170,402,650),nil)),@"known-image");
                decision=[[PGImageGate new] decisionForScreen:s application:application];
                Require([decision.outcomeScene isEqual:@"image_preview"] && decision.action!=PGOverlayActionNone,@"must obtain positive preview evidence from production ImageGate");
            }
            if([kind isEqual:@"known_overlay"] || [kind isEqual:@"unknown_overlay"])
            {
                PGOverlayGate *overlay=[PGOverlayGate new];
                s=NavigationScreen(WithBody(Snapshot(XCUIElementTypeButton,@"app.subscribe",@"Subscribe $9.99 per month",CGRectMake(20,650,360,54),nil)),@"known-overlay");
                decision=[overlay decisionForScreen:s application:application];
                Require(decision.outcomeScene.length>0 && decision.action!=PGOverlayActionNone,@"must obtain known outcome from production OverlayGate");
                if([kind isEqual:@"unknown_overlay"])
                {
                    a[@"warmup_known_overlay"]=[PGObservationTrace fieldsForDecision:decision];
                    s=NavigationScreen(NavigationShell(NO),@"overlay-absence");
                    decision=[overlay decisionForScreen:s application:application];
                    Require(decision.action==PGOverlayActionOperate && decision.outcomeScene==nil,@"production overlay absence must be an unknown safety hold");
                }
            }
            if([kind isEqual:@"known_outside"] || [kind isEqual:@"none_outside"])
            {
                s=NavigationScreen([kind isEqual:@"known_outside"] ? WithBody(PlatformMarker(@"")) : BusinessBody(),@"outside-decision");
                decision=[[PGOutsideGate new] decisionForScreen:s];
                Require(decision.action==([kind isEqual:@"known_outside"] ? PGOverlayActionForeground : PGOverlayActionNone),@"outside decision must come from real platform evidence or ordinary-page negative");
                Require(decision.outcomeScene==nil,@"outside marker proves interruption does not require outcomeScene");
            }
            if([kind isEqual:@"unknown_image"])
            {
                s=NavigationScreen(NavigationShell(NO),@"slow-image"); s.source=@"screenshot"; s.usePoints=NO; s.fixtureSnapshot.elapsedMillis=1601;
                decision=[[PGImageGate new] decisionForScreen:s application:application];
                Require(decision.action==PGOverlayActionOperate && decision.outcomeScene==nil && s.fixtureSnapshotCalls>0,@"must obtain unknown safety hold from real slow-snapshot ImageGate");
            }
            if([kind isEqual:@"none_with_known_outcome"])
            {
                // Deliberately constructed API input: evidence text cannot
                // override action=None. This is not a detector-produced scene.
                decision=[PGOverlayDecision new]; decision.outcomeScene=@"image_preview";
                a[@"decision_provenance"]=@"constructed None+outcome API boundary input; not a production detection";
            }
            Require(decision!=nil,@"handoff fixture did not produce a decision");
            a[@"takeover_screen"]=NavigationFields(s); a[@"takeover_decision"]=[PGObservationTrace fieldsForDecision:decision];
            now=104; a[@"handoff_api"]=NavigationHandoff(gate,decision,scene);
            now=104.5; s=NavigationScreen(NavigationShell(NO),@"handoff-next-shell");
            CheckDecision(NavigationObserve(gate,s,a,@"next_shell"),@"WAIT");
            now=107.5; s=NavigationScreen(NavigationShell(NO),@"handoff-later-shell");
            PGOverlayDecision *d=NavigationObserve(gate,s,a,@"after_three_seconds");
            CheckDecision(d,[handoffCase[@"interrupts"] boolValue] ? @"BACK" : @"WAIT"); CheckPolicy(d,s,YES,a);
            now=111; s=NavigationScreen(NavigationShell(NO),@"handoff-budget-spent");
            CheckDecision(NavigationObserve(gate,s,a,@"no_repeated_back"),@"WAIT");
        });
    scenario(@"navigation_known_overlay_interrupt_starts_fresh_three_second_episode", ^(NSMutableDictionary *a) {
        __block NSTimeInterval now=100; id gate=NavigationGate(^{return now;});
        PGStepScreen *s=NavigationScreen(NavigationShell(NO),@"first-shell"); CheckDecision(NavigationObserve(gate,s,a,@"initial"),@"WAIT");
        now=103; s=NavigationScreen(NavigationShell(NO),@"first-back"); CheckDecision(NavigationObserve(gate,s,a,@"before_interruption_back"),@"BACK");
        now=104; PGHostPublicSnapshot *known=WithBody(Snapshot(XCUIElementTypeButton,@"app.subscribe",@"Subscribe $9.99 per month",CGRectMake(20,650,360,54),nil));
        s=NavigationScreen(known,@"known-overlay"); PGOverlayDecision *overlay=NavigationObserve(gate,s,a,@"known_takeover");
        Require(overlay.action!=PGOverlayActionNone && [a[@"known_takeover"][@"calls"] containsObject:@"interrupt:overlay"] && ![a[@"known_takeover"][@"calls"] containsObject:@"transition"], @"known overlay must interrupt previous unknown episode through production API, before new shell");
        now=104.5; s=NavigationScreen(NavigationShell(YES),@"new-shell"); CheckDecision(NavigationObserve(gate,s,a,@"new_episode_initial_wait"),@"WAIT");
        now=107.499; s=NavigationScreen(NavigationShell(YES),@"new-before-deadline"); CheckDecision(NavigationObserve(gate,s,a,@"new_episode_before_three_seconds"),@"WAIT");
        now=107.5; s=NavigationScreen(NavigationShell(YES),@"new-back"); PGOverlayDecision *d=NavigationObserve(gate,s,a,@"new_episode_back"); CheckDecision(d,@"BACK"); CheckPolicy(d,s,YES,a);
        now=111; s=NavigationScreen(NavigationShell(YES),@"new-held"); CheckDecision(NavigationObserve(gate,s,a,@"new_episode_budget_spent"),@"WAIT");
    });
    scenario(@"navigation_real_body_clears_hold_and_allows_next_episode", ^(NSMutableDictionary *a) {
        __block NSTimeInterval now=100; id gate=NavigationGate(^{return now;});
        PGStepScreen *s=NavigationScreen(NavigationShell(NO),@"first-shell"); CheckDecision(NavigationObserve(gate,s,a,@"shell"),@"WAIT");
        now=103; s=NavigationScreen(NavigationShell(NO),@"first-back"); CheckDecision(NavigationObserve(gate,s,a,@"back"),@"BACK");
        now=104; s=NavigationScreen(BusinessBody(),@"ready-body"); PGOverlayDecision *d=NavigationObserve(gate,s,a,@"body"); CheckDecision(d,nil); CheckPolicy(d,s,NO,a);
        now=105; s=NavigationScreen(NavigationShell(YES),@"second-shell"); CheckDecision(NavigationObserve(gate,s,a,@"new_episode"),@"WAIT");
        now=108; s=NavigationScreen(NavigationShell(YES),@"second-back"); CheckDecision(NavigationObserve(gate,s,a,@"new_episode_back"),@"BACK");
    });
    // No reconstructed metadata is allowed to masquerade as fresh evidence.
    for(NSString *variant in @[@"missing_navigation", @"missing_source_id", @"mismatched_source_id", @"missing_screen_id", @"both_ids_nil", @"failed_snapshot"])
        scenario([@"navigation_unknown_" stringByAppendingString:variant], ^(NSMutableDictionary *a) {
            // Use body=false-vs-unknown contrast: even otherwise-ready body
            // cannot clear a hold when its observation provenance is absent.
            PGStepScreen *s=NavigationScreen(BusinessBody(),@"current");
            Require(SnapshotField(s.fixtureSnapshot,@"navigationOnly")!=nil,@"new structure property unavailable");
            if([variant isEqual:@"missing_navigation"]) [s.fixtureSnapshot setValue:nil forKey:@"navigationOnly"];
            if([@[@"missing_source_id",@"both_ids_nil"] containsObject:variant]) [s.fixtureSnapshot setValue:nil forKey:@"sourceObservationID"];
            if([variant isEqual:@"mismatched_source_id"]) [s.fixtureSnapshot setValue:@"previous-observation" forKey:@"sourceObservationID"];
            if([@[@"missing_screen_id",@"both_ids_nil"] containsObject:variant]) s.observationID=nil;
            if([variant isEqual:@"failed_snapshot"]) s.fixtureSnapshot.failure=@"host unreadable snapshot";
            PGOverlayDecision *d=NavigationObserve(NavigationGate(^{return 100.0;}),s,a,@"decision"); CheckDecision(d,@"WAIT"); CheckPolicy(d,s,YES,a);
        });
    scenario(@"navigation_gate_reuses_same_fixture_snapshot_each_call", ^(NSMutableDictionary *a) {
        PGStepScreen *s=NavigationScreen(NavigationShell(NO),@"same-observation"); PGStepSnapshot *snapshot=s.fixtureSnapshot;
        id gate=NavigationGate(^{return 100.0;});
        CheckDecision(NavigationObserve(gate,s,a,@"first"),@"WAIT"); NSUInteger first=s.fixtureSnapshotCalls;
        CheckDecision(NavigationObserve(gate,s,a,@"repeat"),@"WAIT");
        Require(first>0 && s.fixtureSnapshotCalls>first && s.fixtureSnapshot==snapshot && s.capturedSnapshot==snapshot, @"each gate read must use snapshotInApplication's same fixture, never recapture or substitute nodes");
    });
    for(NSNumber *ready in @[@NO,@YES])
        scenario(ready.boolValue ? @"navigation_metadata_body_roundtrip" : @"navigation_metadata_shell_roundtrip", ^(NSMutableDictionary *a) {
            PGStepScreen *s=NavigationScreen(ready.boolValue ? BusinessBody() : NavigationShell(YES),@"metadata-observation");
            NSDictionary *fields=[PGObservationTrace fieldsForSnapshot:s.fixtureSnapshot]; a[@"encoded"]=fields;
            NSError *error=nil; PGStepSnapshot *decoded=[PGObservationTrace snapshotFromFields:fields error:&error];
            a[@"error"]=JSONValue(error.localizedDescription);
            Require(decoded!=nil && [fields[@"complete"] boolValue], @"production snapshot codec must accept structure evidence");
            Require([fields[@"structureVersion"] isEqual:@1] && [fields[@"navigationOnly"] isEqual:@(!ready.boolValue)] && [fields[@"bodyAvailable"] isEqual:ready] && [fields[@"sourceObservationID"] isEqual:s.observationID], @"encoded structure metadata must preserve version, navigation, body readiness and source generation");
            s.fixtureSnapshot=decoded; a[@"decoded"]=NavigationFields(s);
            PGOverlayDecision *d=NavigationObserve(NavigationGate(^{return 100.0;}),s,a,@"decision");
            CheckDecision(d,ready.boolValue ? nil : @"WAIT"); CheckPolicy(d,s,!ready.boolValue,a);
        });
    scenario(@"navigation_metadata_legacy_fields_remain_unknown", ^(NSMutableDictionary *a) {
        PGStepScreen *s=NavigationScreen(BusinessBody(),@"legacy-observation");
        NSMutableDictionary *fields=[[PGObservationTrace fieldsForSnapshot:s.fixtureSnapshot] mutableCopy];
        [fields removeObjectsForKeys:@[@"structureVersion",@"navigationOnly",@"bodyAvailable",@"sourceObservationID"]]; a[@"legacy_input"]=fields;
        PGStepSnapshot *decoded=[PGObservationTrace snapshotFromFields:fields error:NULL];
        Require(decoded!=nil && SnapshotField(decoded,@"navigationOnly")==nil && SnapshotField(decoded,@"sourceObservationID")==nil && ![SnapshotField(decoded,@"bodyAvailable") boolValue], @"legacy must preserve absent evidence as nil/default NO, never infer from flattened nodes");
        s.fixtureSnapshot=decoded; a[@"decoded"]=NavigationFields(s);
        NSDictionary *encoded=[PGObservationTrace fieldsForSnapshot:decoded]; a[@"reencoded"]=encoded;
        Require(encoded[@"structureVersion"]==nil && encoded[@"navigationOnly"]==nil && encoded[@"bodyAvailable"]==nil && encoded[@"sourceObservationID"]==nil, @"legacy roundtrip must not fabricate fresh structure evidence");
        PGOverlayDecision *d=NavigationObserve(NavigationGate(^{return 100.0;}),s,a,@"decision"); CheckDecision(d,@"WAIT"); CheckPolicy(d,s,YES,a);
    });
    scenario(@"navigation_metadata_missing_source_stays_unbound", ^(NSMutableDictionary *a) {
        PGStepScreen *s=NavigationScreen(BusinessBody(),@"current-observation"); [s.fixtureSnapshot setValue:nil forKey:@"sourceObservationID"];
        NSDictionary *fields=[PGObservationTrace fieldsForSnapshot:s.fixtureSnapshot]; a[@"encoded"]=fields;
        Require(fields[@"sourceObservationID"]==NSNull.null, @"missing source generation must encode null, not screen generation");
        s.fixtureSnapshot=[PGObservationTrace snapshotFromFields:fields error:NULL];
        Require(s.fixtureSnapshot!=nil && SnapshotField(s.fixtureSnapshot,@"sourceObservationID")==nil, @"decoder must preserve unknown provenance");
        PGOverlayDecision *d=NavigationObserve(NavigationGate(^{return 100.0;}),s,a,@"decision"); CheckDecision(d,@"WAIT"); CheckPolicy(d,s,YES,a);
    });
    for(NSString *variant in @[@"missing_body",@"missing_navigation",@"missing_version",@"unsupported_version",@"navigation_string",@"body_string",@"numeric_source_id"])
        scenario([@"navigation_metadata_reject_" stringByAppendingString:variant], ^(NSMutableDictionary *a) {
            PGStepScreen *s=NavigationScreen(NavigationShell(NO),@"malformed-metadata");
            NSMutableDictionary *fields=[[PGObservationTrace fieldsForSnapshot:s.fixtureSnapshot] mutableCopy];
            if([variant isEqual:@"missing_body"]) [fields removeObjectForKey:@"bodyAvailable"];
            if([variant isEqual:@"missing_navigation"]) [fields removeObjectForKey:@"navigationOnly"];
            if([variant isEqual:@"missing_version"]) [fields removeObjectForKey:@"structureVersion"];
            if([variant isEqual:@"unsupported_version"]) fields[@"structureVersion"]=@2;
            if([variant isEqual:@"navigation_string"]) fields[@"navigationOnly"]=@"YES";
            if([variant isEqual:@"body_string"]) fields[@"bodyAvailable"]=@"NO";
            if([variant isEqual:@"numeric_source_id"]) fields[@"sourceObservationID"]=@42;
            a[@"input"]=fields; NSError *error=nil;
            PGStepSnapshot *decoded=[PGObservationTrace snapshotFromFields:fields error:&error]; a[@"error"]=JSONValue(error.localizedDescription);
            Require(decoded==nil && error!=nil, @"malformed or incomplete structure contract must be rejected by production codec");
        });
    for(NSString *kind in @[@"outside", @"overlay", @"image"])
        scenario([@"navigation_known_gate_priority_" stringByAppendingString:kind], ^(NSMutableDictionary *a) {
            PGHostPublicSnapshot *root=NavigationShell(NO);
            if([kind isEqual:@"outside"]) root=WithBody(PlatformMarker(@""));
            if([kind isEqual:@"overlay"]) root=WithBody(Snapshot(XCUIElementTypeButton,@"app.subscribe",@"Subscribe $9.99 per month",CGRectMake(20,650,360,54),nil));
            if([kind isEqual:@"image"]) { root=WithBody(Snapshot(XCUIElementTypeImage,@"app.preview",@"Photo preview",CGRectMake(0,170,402,650),nil)); }
            PGStepScreen *s=NavigationScreen(root,@"known-scene");
            PGOverlayDecision *d=NavigationObserve(NavigationGate(^{return 100.0;}),s,a,@"decision");
            Require(d.action!=PGOverlayActionNone && ![a[@"decision"][@"calls"] containsObject:@"transition"], @"known outside/overlay/image must win before transition gate");
            Require([a[@"decision"][@"scene"] isEqual:kind], @"expected known gate did not supply protected decision");
            CheckPolicy(d,s,YES,a);
        });
}

// Real public converter + production filter/enrichment/readiness, no replacement
// strategy. Optional property access keeps these counterexamples runnable against
// archived runtime that predates enabled evidence.
static id Enabled(PGElementNode *n)
{
    return [n respondsToSelector:NSSelectorFromString(@"enabled")] ? [n valueForKey:@"enabled"] : nil;
}
static void SetEnabled(PGElementNode *n, id value)
{
    if([n respondsToSelector:NSSelectorFromString(@"setEnabled:")]) [n setValue:value forKey:@"enabled"];
}
static NSArray *Convert(PGHostPublicSnapshot *root)
{
    PGSnapshotApplication *app=[PGSnapshotApplication new]; app.root=root;
    return [PGSnapshotTree nodesFromApplication:app pageName:NULL outsideApp:NULL];
}
static void EnabledScenarios(NSMutableArray *results)
{
    void (^run)(NSString *, void (^)(NSMutableDictionary *))=^(NSString *name, void (^body)(NSMutableDictionary *)) {
        NSMutableDictionary *row=[@{@"name":name,@"passed":@NO} mutableCopy];
        @try { body(row); row[@"passed"]=@YES; }
        @catch(NSException *e) { row[@"reason"]=e.reason ?: e.name; }
        [results addObject:row];
    };
    for(NSNumber *type in @[@(XCUIElementTypeButton),@(XCUIElementTypeStaticText),@(XCUIElementTypeSwitch),@(XCUIElementTypeTextField),@(XCUIElementTypeImage)])
        for(NSNumber *value in @[@NO,@YES])
            run([NSString stringWithFormat:@"enabled_public_type_%ld_%@",(long)type.integerValue,value.boolValue ? @"true" : @"false"],^(NSMutableDictionary *a){
                PGHostPublicSnapshot *raw=Snapshot(type.integerValue,@"ordinary.control",@"Next",CGRectMake(20,600,300,50),nil); raw.enabled=value.boolValue;
                NSArray *nodes=Convert(Root(@[raw])); PGElementNode *n=nodes.firstObject;
                a[@"raw_enabled"]=value; a[@"converted_enabled"]=JSONValue(Enabled(n));
                Require(nodes.count==1 && [Enabled(n) isEqual:value],@"public enabled evidence was lost");
                Require(n.visible,@"disabled must not mean invisible or remove semantic evidence");
                if(!value.boolValue) Require(![PGActionFilter includeNode:n kind:PGActionFilterEnabled visits:0],@"known disabled target reached ordinary candidates");
                else if(type.integerValue!=XCUIElementTypeStaticText) Require([PGActionFilter includeNode:n kind:PGActionFilterEnabled visits:0],@"enabled ordinary control lost eligibility");
            });
    for(NSNumber *parent in @[@NO,@YES])
        run([@"enabled_parent_child_independent_" stringByAppendingString:parent.stringValue],^(NSMutableDictionary *a){
            PGHostPublicSnapshot *child=Snapshot(XCUIElementTypeButton,@"child",@"Next",CGRectMake(20,600,300,50),nil); child.enabled=!parent.boolValue;
            PGHostPublicSnapshot *container=Snapshot(XCUIElementTypeOther,@"container",@"",CGRectMake(0,0,390,844),@[child]); container.enabled=parent.boolValue;
            PGElementNode *n=Convert(Root(@[container])).firstObject;
            a[@"parent_enabled"]=parent; a[@"child_enabled"]=@(!parent.boolValue); a[@"converted"]=JSONValue(Enabled(n));
            Require([Enabled(n) isEqual:@(!parent.boolValue)],@"direct public evidence must not be fabricated from a parent attribute");
        });
    for(id value in @[@NO,@YES,NSNull.null,@"false",@0])
        run([NSString stringWithFormat:@"enabled_stub_boolean_contract_%@_%@",NSStringFromClass([value class]),value],^(NSMutableDictionary *a){
            NSMutableDictionary *info=[@{@"type":@"Button",@"identifier":@"control",@"label":@"Next",@"visible":@YES,@"interactive":@YES,@"clickable":@YES,@"rect":@{@"left":@20,@"top":@600,@"width":@300,@"height":@50}} mutableCopy];
            info[@"enabled"]=value;
            PGElementNode *n=[PGElementNode nodesFromResult:@[@{@"elem_info":info}]].firstObject;
            a[@"input"]=value; a[@"converted"]=JSONValue(Enabled(n));
            BOOL boolean=CFGetTypeID((__bridge CFTypeRef)value)==CFBooleanGetTypeID();
            Require(boolean ? [Enabled(n) isEqual:value] : Enabled(n)==nil,@"only a source boolean may become known enabled evidence");
            Require([PGActionFilter includeNode:n kind:PGActionFilterEnabled visits:0] == (!boolean || [value boolValue]),@"unknown must preserve legacy selection, known false must reject");
        });
    run(@"enabled_legacy_missing_remains_unknown",^(NSMutableDictionary *a){
        PGElementNode *n=ReturnNode(@"ordinary",@"Next",(PGElementRect){20,600,300,50});
        Require(Enabled(n)==nil && [PGActionFilter includeNode:n kind:PGActionFilterEnabled visits:0],@"missing is unknown, not disabled or a manufactured true");
    });
    for(id value in @[@NO,@YES,NSNull.null])
        run([@"enabled_visual_fill_" stringByAppendingFormat:@"%@",value],^(NSMutableDictionary *a){
            PGElementNode *n=ReturnNode(@"ordinary",@"Next",(PGElementRect){32,748,338,70}); n.type=@"StaticText"; n.clickable=NO; n.interactive=NO;
            SetEnabled(n,value==NSNull.null ? nil : value);
            NSMutableData *gray=[NSMutableData dataWithLength:402*874]; memset(gray.mutableBytes,255,gray.length); uint8_t *bytes=gray.mutableBytes;
            for(NSInteger y=748;y<818;y++) for(NSInteger x=32;x<370;x++) bytes[y*402+x]=120;
            NSUInteger promoted=0; PGElementNode *control=[PGVisualControlEvidence nodes:@[n] gray:gray width:402 height:874 screenSize:CGSizeMake(402,874) promoted:&promoted].firstObject;
            a[@"source"]=value; a[@"promoted"]=@(promoted); a[@"result_enabled"]=JSONValue(Enabled(control));
            Require(promoted==([value isEqual:@NO] ? 0 : 1),@"filled pixels must not override explicit disabled evidence");
            Require([JSONValue(Enabled(control)) isEqual:value],@"visual copy must preserve known and unknown evidence");
        });
    run(@"enabled_disabled_button_ancestor_blocks_true_text_child",^(NSMutableDictionary *a){
        PGHostPublicSnapshot *child=Snapshot(XCUIElementTypeStaticText,@"label",@"Next",CGRectMake(20,600,300,50),nil);
        PGHostPublicSnapshot *parent=Snapshot(XCUIElementTypeButton,@"button",@"",CGRectMake(20,600,300,50),@[child]); parent.enabled=NO;
        NSArray *nodes=Convert(Root(@[parent])); a[@"node_count"]=@(nodes.count);
        for(PGElementNode *n in nodes) Require([Enabled(n) isEqual:@NO],@"a disabled semantic control blocks its descendants even if child itself reports true");
    });
    for(NSNumber *known in @[@NO,@YES])
        run([@"enabled_pixel_filter_current_evidence_" stringByAppendingString:known.stringValue],^(NSMutableDictionary *a){
            PGHostPublicSnapshot *raw=Snapshot(XCUIElementTypeButton,@"button",@"Next",CGRectMake(190,600,20,40),nil); raw.enabled=known.boolValue;
            NSArray *semantic=Convert(Root(@[raw])); PGElementNode *pixel=ReturnNode(@"",@"",(PGElementRect){200,1160,400,160});
            NSArray *result=[PGSnapshotTree respondsToSelector:@selector(pixelNodes:avoidingDisabledInSnapshotNodes:pixelSize:screenSize:)] ?
                [PGSnapshotTree pixelNodes:@[pixel] avoidingDisabledInSnapshotNodes:semantic pixelSize:CGSizeMake(780,1688) screenSize:CGSizeMake(390,844)] : @[pixel];
            a[@"kept"]=@(result.count); Require(result.count==(known.boolValue ? 1 : 0),@"fresh disabled evidence must invalidate even cached pixel candidates in pixel coordinates");
        });
    run(@"enabled_disabled_control_correction_refused",^(NSMutableDictionary *a){
        PGHostPublicSnapshot *raw=Button(@"Next"); raw.enabled=NO; NSArray *nodes=Convert(Root(@[raw]));
        Require([PGSnapshotTree controlCoveringRect:((PGElementNode *)nodes.firstObject).rect inNodes:nodes]==nil,@"pixel correction must not select disabled semantic control");
    });
    run(@"enabled_hole_center_cannot_override_disabled_semantics",^(NSMutableDictionary *a){
        PGHostPublicSnapshot *raw=Snapshot(XCUIElementTypeButton,@"disabled",@"Next",CGRectMake(190,600,20,40),nil); raw.enabled=NO;
        NSArray *semantic=Convert(Root(@[raw])); PGElementNode *hole=ReturnNode(@"",@"",(PGElementRect){100,580,200,80});
        NSArray *merged=[PGSnapshotTree nodesByAddingHoles:@[hole] toSnapshotNodes:semantic pixelSize:CGSizeMake(390,844) screenSize:CGSizeMake(390,844)];
        a[@"output_count"]=@(merged.count);
        Require(merged.count==1,@"pixel center in known disabled control must not bypass source evidence even with small overlap");
    });
    run(@"enabled_hole_scaling_preserves_evidence",^(NSMutableDictionary *a){
        PGElementNode *hole=ReturnNode(@"",@"",(PGElementRect){20,600,300,50}); SetEnabled(hole,@NO);
        PGElementNode *scaled=[PGSnapshotTree nodesByAddingHoles:@[hole] toSnapshotNodes:@[] pixelSize:CGSizeMake(780,1688) screenSize:CGSizeMake(390,844)].firstObject;
        Require([Enabled(scaled) isEqual:@NO] && ![PGActionFilter includeNode:scaled kind:PGActionFilterEnabled visits:0],@"coordinate scaling must not erase false");
    });
    run(@"enabled_readiness_refresh_rejects_disabled_same_identity",^(NSMutableDictionary *a){
        PGHostPublicSnapshot *raw=Button(@"Next"); NSArray *source=Convert(Root(@[raw])); PGOperate *op=[PGOperate clickOnNode:source.firstObject];
        raw.enabled=NO; NSArray *current=Convert(Root(@[raw])); PGTargetReadiness *r=[PGTargetReadiness new];
        PGTargetReadinessStatus state=PGTargetReadinessWait;
        for(NSUInteger i=0;i<3;i++) state=[r prepareOperate:op sourceNodes:source observedNodes:current activity:@"Example" readable:YES now:1+i*.1];
        a[@"last_state"]=@(state); Require(state==PGTargetReadinessCancelled,@"fresh same-identity disabled evidence must cancel before injection");
    });
    for(NSNumber *hasOther in @[@NO,@YES])
        run([@"enabled_selector_preserves_other_target_or_back_" stringByAppendingString:hasOther.stringValue],^(NSMutableDictionary *a){
            PGHostPublicSnapshot *off=Snapshot(XCUIElementTypeButton,@"disabled",@"Next",CGRectMake(20,600,300,50),nil); off.enabled=NO;
            PGHostPublicSnapshot *on=Snapshot(XCUIElementTypeButton,@"available",@"Other",CGRectMake(20,500,300,50),nil);
            NSArray *nodes=Convert(Root(hasOther.boolValue ? @[off,on] : @[off]));
            PGOperateSelector *selector=[[PGOperateSelector alloc] initWithKind:PGAgentKindSataRL]; selector.space=CGSizeMake(390,844);
            PGOperate *operate=[selector operateForNodes:nodes activity:@"Fixture" reward:0]; a[@"selected"]=operate.dictionary;
            Require(hasOther.boolValue ? ([operate.act isEqual:@"CLICK"] && operate.rect.top==500 && [operate.text isEqual:@"Other"]) : [operate.act isEqual:@"BACK"],@"disabled selection must not consume other target or destroy safe fallback");
        });
    run(@"enabled_reenabled_identity_is_reachable_without_hash_change",^(NSMutableDictionary *a){
        PGHostPublicSnapshot *raw=Button(@"Next"); raw.enabled=NO; NSArray *off=Convert(Root(@[raw]));
        raw.enabled=YES; NSArray *on=Convert(Root(@[raw]));
        Require([PGElementNode fingerprintOfNodes:off]==[PGElementNode fingerprintOfNodes:on],@"availability must not rewrite legacy page identity");
        PGTargetReadiness *r=[PGTargetReadiness new]; PGOperate *op=[PGOperate clickOnNode:on.firstObject];
        Require([r prepareOperate:op sourceNodes:on observedNodes:on activity:@"Fixture" readable:YES now:1]==PGTargetReadinessWait,@"reenabled still stabilizes");
        Require([r prepareOperate:op sourceNodes:on observedNodes:Convert(Root(@[raw])) activity:@"Fixture" readable:YES now:1.1]==PGTargetReadinessReady,@"fresh reenabled target should become ready again");
    });
    for(NSNumber *type in @[@(XCUIElementTypeSegmentedControl),@(XCUIElementTypeStepper),@(XCUIElementTypePageIndicator),@(XCUIElementTypeColorWell)])
        run([@"enabled_compound_control_ancestor_" stringByAppendingString:type.stringValue],^(NSMutableDictionary *a){
            PGHostPublicSnapshot *child=Snapshot(XCUIElementTypeButton,@"child",@"Next",CGRectMake(20,600,300,50),nil);
            PGHostPublicSnapshot *parent=Snapshot(type.integerValue,@"parent",@"",CGRectMake(20,600,300,50),@[child]); parent.enabled=NO;
            NSArray *nodes=Convert(Root(@[parent]));
            for(PGElementNode *n in nodes) Require([Enabled(n) isEqual:@NO] && ![PGActionFilter includeNode:n kind:PGActionFilterEnabled visits:0],@"raw enum disabled compound control must block actionable children");
        });
    for(NSNumber *merge in @[@NO,@YES])
        run([@"enabled_pixel_edge_overlap_random_point_" stringByAppendingString:merge.stringValue],^(NSMutableDictionary *a){
            PGHostPublicSnapshot *raw=Snapshot(XCUIElementTypeButton,@"disabled",@"Next",CGRectMake(250,600,20,40),nil); raw.enabled=NO;
            NSArray *semantic=Convert(Root(@[raw])); PGElementNode *pixel=ReturnNode(@"",@"",(PGElementRect){100,580,200,80});
            NSArray *out=merge.boolValue ? [PGSnapshotTree nodesByAddingHoles:@[pixel] toSnapshotNodes:semantic pixelSize:CGSizeMake(390,844) screenSize:CGSizeMake(390,844)] : [PGSnapshotTree pixelNodes:@[pixel] avoidingDisabledInSnapshotNodes:semantic pixelSize:CGSizeMake(390,844) screenSize:CGSizeMake(390,844)];
            a[@"output_count"]=@(out.count); a[@"possible_random_point"]=@[@255,@620];
            Require(out.count==(merge.boolValue ? 1 : 0),@"random point inside pixel candidate can hit disabled edge even though its center and majority area are clear");
        });
    run(@"enabled_purchase_classifier_keeps_disabled_nonpurchase_evidence",^(NSMutableDictionary *a){
        PGHostPublicSnapshot *purchase=Snapshot(XCUIElementTypeButton,@"offer",@"Buy",CGRectMake(20,600,300,50),nil);
        PGHostPublicSnapshot *ordinary=Snapshot(XCUIElementTypeButton,@"next",@"Next",CGRectMake(20,500,300,50),nil); ordinary.enabled=NO;
        NSArray *nodes=Convert(Root(@[purchase,ordinary]));
        Require(![[PGOverlayGate new] nodesArePurchaseOnly:nodes],@"candidate enabled must not silently redefine the legacy purchase-only scene classification");
    });
    run(@"enabled_disabled_paywall_evidence_stays_protected",^(NSMutableDictionary *a){
        PGHostPublicSnapshot *purchase=Snapshot(XCUIElementTypeButton,@"offer",@"Subscribe $9.99 per month",CGRectMake(20,600,300,50),nil); purchase.enabled=NO;
        NSArray *nodes=Convert(Root(@[purchase,Snapshot(XCUIElementTypeButton,@"close",@"Close",CGRectMake(320,60,60,44),nil)]));
        PGStepScreen *screen=[PGStepScreen new]; screen.nodes=nodes; screen.usePoints=YES; screen.fingerprint=1; screen.screenSize=CGSizeMake(390,844); screen.pixelSize=screen.screenSize;
        PGOverlayDecision *d=[[PGOverlayGate new] decisionForScreen:screen application:[PGSnapshotApplication new]];
        a[@"decision"]=[PGObservationTrace fieldsForDecision:d];
        Require(nodes.count==2 && d.action==PGOverlayActionOperate && [d.operate.act isEqual:@"CLICK"] && d.operate.rect.top==60,@"disabled price/offer must remain available to protection classifier");
    });
    run(@"membership_home_with_ordinary_control_stays_explorable",^(NSMutableDictionary *a){
        NSArray *nodes=Convert(Root(@[
            Snapshot(XCUIElementTypeStaticText,@"estimate",@"US$ 0",CGRectMake(20,120,120,40),nil),
            Snapshot(XCUIElementTypeStaticText,@"banner",@"Premium",CGRectMake(20,180,200,40),nil),
            Snapshot(XCUIElementTypeButton,@"identify",@"Identificar",CGRectMake(20,240,160,44),nil),
        ]));
        PGStepScreen *screen=[PGStepScreen new]; screen.nodes=nodes; screen.usePoints=YES; screen.fingerprint=1; screen.screenSize=CGSizeMake(390,844); screen.pixelSize=screen.screenSize;
        PGOverlayDecision *d=[[PGOverlayGate new] decisionForScreen:screen application:[PGSnapshotApplication new]];
        a[@"decision"]=[PGObservationTrace fieldsForDecision:d];
        BOOL paywallLadder=d.action==PGOverlayActionOperate && ([d.operate.act isEqual:@"BACK"] || [d.operate.act isEqual:@"RESTART"] || [d.outcomeScene isEqual:@"paywall"]);
        Require(!paywallLadder && ![d.outcomeScene isEqual:@"paywall"],@"price and membership copy must not capture a screen that still has an ordinary control");
    });
    run(@"membership_price_without_ordinary_control_stays_paywall",^(NSMutableDictionary *a){
        NSArray *nodes=Convert(Root(@[
            Snapshot(XCUIElementTypeStaticText,@"banner",@"Premium",CGRectMake(20,180,200,40),nil),
            Snapshot(XCUIElementTypeStaticText,@"price",@"$9.99",CGRectMake(20,240,120,40),nil),
        ]));
        PGStepScreen *screen=[PGStepScreen new]; screen.nodes=nodes; screen.usePoints=YES; screen.fingerprint=1; screen.screenSize=CGSizeMake(390,844); screen.pixelSize=screen.screenSize;
        PGOverlayDecision *d=[[PGOverlayGate new] decisionForScreen:screen application:[PGSnapshotApplication new]];
        a[@"decision"]=[PGObservationTrace fieldsForDecision:d];
        Require([d.outcomeScene isEqual:@"paywall"] && d.action==PGOverlayActionOperate && ([d.operate.act isEqual:@"BACK"] || [d.operate.act isEqual:@"CLICK"] || [d.operate.act isEqual:@"RESTART"]),@"price and membership without an ordinary control remain on the paywall path");
    });
}

// Dynamic dispatch keeps this same test source buildable against the frozen
// Photos-only implementation. A missing Documents API is a behavioral failure,
// never a replacement classifier implemented by the host test.
static NSString *PickerCanonicalActivity(NSArray<PGElementNode *> *nodes, NSString *activity)
{
    SEL selector = NSSelectorFromString(@"canonicalActivityForPickerInNodes:activity:");
    if([PGSystemPicker respondsToSelector:selector])
    {
        NSString *(*invoke)(id, SEL, NSArray *, NSString *) =
            (NSString *(*)(id, SEL, NSArray *, NSString *))[PGSystemPicker methodForSelector:selector];
        return invoke(PGSystemPicker.class, selector, nodes, activity);
    }
    return [PGSystemPicker photosPickerInNodes:nodes activity:activity] ? @"Peregrine.SystemPhotosPicker" : nil;
}
static PGHostPublicSnapshot *DocumentPublicRoot(NSString *identifier, NSString *label, XCUIElementType type)
{
    // Constructed PUBLIC tree: historical normalized frames do not retain the
    // NavigationBar itself. The real raw-ID/device fixture is a separate test.
    PGHostPublicSnapshot *cancel = Snapshot(XCUIElementTypeButton, @"", @"取消", CGRectMake(20,66,36,36), nil);
    PGHostPublicSnapshot *bar = Snapshot(type, identifier, label, CGRectMake(0,44,390,64), @[cancel]);
    PGHostPublicSnapshot *search = Snapshot(XCUIElementTypeSearchField, @"", @"搜索", CGRectMake(16,143,358,44), nil);
    return Root(@[bar, search, Button(@"Open document")]);
}
static PGStepScreen *DocumentNormalizedScreen(NSString *source, NSString *activity)
{
    PGElementNode *button = ReturnNode(@"app.open", @"Open document", (PGElementRect){30,500,200,44});
    button.controller = activity;
    PGStepScreen *screen = [PGStepScreen new];
    screen.source = source; screen.activity = activity; screen.nodes = @[button];
    screen.screenSize = CGSizeMake(390,844); screen.usePoints = YES;
    screen.hierarchyInspected = YES; screen.outside = NO;
    return screen;
}
static NSDictionary *DocumentGateAudit(PGStepScreen *screen, PGOutsideGate *gate, PGExecutionPolicy *policy)
{
    BOOL inputOutside = screen.outside;
    NSString *inputActivity = screen.activity;
    // This is the documented source contract, not a host ownership predicate.
    NSString *controller = [screen.source isEqual:@"stub"] || inputOutside ? screen.activity : nil;
    NSString *canonical = PickerCanonicalActivity(screen.nodes, controller);
    PGOverlayDecision *decision = [gate decisionForScreen:screen];
    [policy observeDecision:decision scene:@"outside"];
    NSMutableArray *denials = [NSMutableArray array];
    for(NSString *act in @[@"CLICK", @"TYPE", @"SWIPE"])
    {
        PGOperate *op = [PGOperate new]; op.act = act; op.text = @"ordinary document content";
        op.rect = (PGElementRect){30,500,20,20};
        [denials addObject:@{@"act": act, @"denial": JSONValue(Denial(policy,op,screen.nodes,NO))}];
    }
    return @{@"fixture_kind": screen.fixtureSnapshot ? @"real public snapshot conversion; explicit gate/policy handoff" : @"normalized source input; converter not executed",
        @"input_outside": @(inputOutside), @"input_activity": JSONValue(inputActivity),
        @"controller_input": JSONValue(controller), @"canonical": JSONValue(canonical),
        @"legacy_photos_only": @([PGSystemPicker photosPickerInNodes:screen.nodes activity:controller]),
        @"screen": NavigationFields(screen), @"gate_action": @(decision.action),
        @"gate_outside": @(screen.outside), @"gate_operate": JSONValue(decision.operate.dictionary),
        @"policy_protected": @(policy.protectedScene), @"ordinary_denials": denials,
        @"injections": @(PGTestTapCount)};
}
static NSDictionary *DocumentAudit(PGStepScreen *screen)
{
    return DocumentGateAudit(screen,[PGOutsideGate new],[[PGExecutionPolicy alloc] initWithAllowsRestart:NO]);
}
static void CheckDocumentAudit(NSDictionary *audit, BOOL document)
{
    Require(document ? [audit[@"canonical"] isEqual:@"Peregrine.SystemDocumentPicker"] : audit[@"canonical"] == NSNull.null,
        @"Documents ownership must be established by the production canonical API, not labels or untrusted activities");
    Require(![audit[@"legacy_photos_only"] boolValue], @"legacy Photos API must remain Photos-only");
    Require([audit[@"gate_action"] integerValue] == (document ? PGOverlayActionForeground : PGOverlayActionNone) &&
        [audit[@"gate_outside"] boolValue] == document && audit[@"gate_operate"] == NSNull.null,
        @"OutsideGate must isolate Documents through Foreground without selecting content; ordinary file UI must pass");
    Require([audit[@"policy_protected"] boolValue] == document, @"policy must follow the real OutsideGate decision");
    for(NSDictionary *row in audit[@"ordinary_denials"])
        Require(document ? [row[@"denial"] isEqual:@"protected_scene"] : row[@"denial"] == NSNull.null,
            @"ordinary CLICK/TYPE/SWIPE permission disagrees with document ownership");
    Require([audit[@"injections"] integerValue] == 0, @"classification and policy tests must not inject input");
}
static BOOL ProductionTextIsCancel(NSString *text)
{
    SEL selector = NSSelectorFromString(@"textIsCancel:");
    if(![PGOverlayRules respondsToSelector:selector]) return NO;
    BOOL (*invoke)(id, SEL, NSString *) = (BOOL (*)(id, SEL, NSString *))[PGOverlayRules methodForSelector:selector];
    return invoke(PGOverlayRules.class,selector,text);
}
static void DocumentCancelSemantics(NSMutableDictionary *audit)
{
    NSMutableArray *cases = [NSMutableArray array], *probes = [NSMutableArray array];
    audit[@"probes"] = probes;
    audit[@"fixture_kind"] = @"normalized current snapshots; real cancel rule, OutsideGate and execution policy; no capture/cache/device execution";
    void (^add)(NSString *, NSString *, BOOL, BOOL, NSDictionary *) =
    ^(NSString *name, NSString *label, BOOL rule, BOOL click, NSDictionary *overrides) {
        NSMutableDictionary *row = [@{@"name":name,@"label":label,@"expected_rule":@(rule),@"expected_click":@(click)} mutableCopy];
        if(overrides) [row addEntriesFromDictionary:overrides]; [cases addObject:row];
    };
    for(NSString *label in @[@"Cancel",@"取消",@"Cancelar",@"Annuler",@"Abbrechen",@"キャンセル",@"취소",@"Annulla",
        @"Отмена",@"Отменить",@"إلغاء",@"Batal",@"iptal",@"hủy",@"ยกเลิก",@"रद्द",@" \nCaNcEl\t"])
        add([@"exact_" stringByAppendingString:label],label,YES,YES,nil);
    for(NSString *label in @[@"Close",@"关闭",@"Dismiss",@"Skip",@"跳过",@"Cancel subscription",@"Cancel all",@"Cancel anytime",@"取消订阅",
        @"Cancel subscription and start a free trial for $9.99 per month",@"Subscribe now for $9.99 per month. Cancel anytime.",@"Cancel\nsubscription",@""])
        add([@"not_cancel_" stringByAppendingString:label],label,NO,NO,nil);
    for(NSString *type in @[@"StaticText",@"Image",@"SearchField"])
        add([@"wrong_type_" stringByAppendingString:type],@"取消",YES,NO,@{@"type":type});
    for(NSString *flag in @[@"visible",@"interactive",@"clickable"])
        add([@"unavailable_" stringByAppendingString:flag],@"取消",YES,NO,@{flag:@NO});
    for(NSArray *geometry in @[
        @[@"wide",@20,@66,@300,@36],@[@"tall",@20,@66,@36,@120],@[@"bottom",@20,@700,@36,@36],
        @[@"center",@180,@66,@36,@36],@[@"offscreen",@(-20),@66,@36,@36],@[@"zero",@20,@66,@0,@0]])
        add([@"invalid_geometry_" stringByAppendingString:geometry[0]],@"取消",YES,NO,
            @{@"rect":[geometry subarrayWithRange:NSMakeRange(1,4)]});
    add(@"ordinary_nonempty_identifier_is_not_label_only_cancel",@"取消",YES,NO,@{@"identifier":@"app.cancel"});
    add(@"ordinary_page_same_cancel_word",@"取消",YES,NO,@{@"page":@"Files",@"outside":@NO});
    add(@"ordinary_canonical_title_without_outside",@"取消",YES,NO,@{@"outside":@NO});
    add(@"other_cover_same_cancel_word",@"取消",YES,NO,@{@"page":@"Example.Dialog"});
    add(@"document_photos_banner_close_only",@"关闭",NO,NO,@{@"rect":@[@350,@132,@30,@22]});
    add(@"document_cancel_with_photos_banner_close",@"取消",YES,YES,@{@"banner":@YES});
    add(@"photos_banner_close_only",@"关闭",NO,NO,@{@"page":@"Peregrine.SystemPhotosPicker",@"rect":@[@350,@132,@30,@22]});
    add(@"photos_label_only_cancel_remains_disallowed",@"取消",YES,NO,@{@"page":@"Peregrine.SystemPhotosPicker"});
    add(@"photos_exact_identifier_with_banner_remains_allowed",@"取消",YES,YES,
        @{@"page":@"Peregrine.SystemPhotosPicker",@"identifier":@"Cancel",@"banner":@YES});
    for(NSDictionary *spec in cases)
    {
        NSArray *rect = spec[@"rect"] ?: @[@20,@66,@36,@36];
        PGElementNode *candidate = ReturnNode(spec[@"identifier"] ?: @"",spec[@"label"],
            (PGElementRect){[rect[0] integerValue],[rect[1] integerValue],[rect[2] integerValue],[rect[3] integerValue]});
        candidate.type = spec[@"type"] ?: @"Button";
        candidate.visible = spec[@"visible"] ? [spec[@"visible"] boolValue] : YES;
        candidate.interactive = spec[@"interactive"] ? [spec[@"interactive"] boolValue] : YES;
        candidate.clickable = spec[@"clickable"] ? [spec[@"clickable"] boolValue] : YES;
        PGStepSnapshot *snapshot = [PGStepSnapshot new];
        snapshot.pageName = spec[@"page"] ?: @"Peregrine.SystemDocumentPicker";
        snapshot.outside = spec[@"outside"] ? [spec[@"outside"] boolValue] : YES;
        candidate.controller = snapshot.pageName;
        PGElementNode *banner = ReturnNode(@"",@"关闭",(PGElementRect){350,132,30,22}); banner.controller = snapshot.pageName;
        snapshot.nodes = [spec[@"banner"] boolValue] ? @[candidate,banner] : @[candidate];
        PGOperate *dismiss = [[PGOutsideGate new] dismissCoveringScreen:CGSizeMake(402,874) snapshot:snapshot];
        PGExecutionPolicy *policy = [[PGExecutionPolicy alloc] initWithAllowsRestart:NO]; [policy holdForScene:@"outside"];
        NSString *before = Denial(policy,dismiss,@[],NO); [policy authorizeCoverDismissal:dismiss];
        PGElementNode *content = ReturnNode(@"content.open",@"Open document",(PGElementRect){80,300,120,44});
        NSMutableArray *nodes = [NSMutableArray array]; for(PGElementNode *node in snapshot.nodes) [nodes addObject:NodeFields(node)];
        [probes addObject:@{@"case":spec,@"rule_result":@(ProductionTextIsCancel(candidate.label)),@"nodes":nodes,
            @"page":snapshot.pageName,@"outside":@(snapshot.outside),@"operate":dismiss.dictionary,
            @"before":JSONValue(before),@"after":JSONValue(Denial(policy,dismiss,@[],NO)),
            @"content_denial":JSONValue(Denial(policy,[PGOperate clickOnNode:content],snapshot.nodes,NO)),
            @"element_denial":JSONValue(Denial(policy,dismiss,@[],YES)),
            @"query_id":JSONValue(dismiss.queryIdentifier),@"query_text":JSONValue(dismiss.queryText)}];
    }
    // Collect every production result before asserting, so a frozen red retains
    // the close/banner/long-command counterexamples even if the API is missing.
    for(NSDictionary *probe in probes)
    {
        NSDictionary *spec = probe[@"case"];
        NSString *name = spec[@"name"]; BOOL click = [spec[@"expected_click"] boolValue];
        Require([probe[@"rule_result"] boolValue] == [spec[@"expected_rule"] boolValue],
            [@"production exact localized Cancel semantics disagree: " stringByAppendingString:name]);
        Require([probe[@"operate"][@"act"] isEqual:click ? @"CLICK" : @"SWIPE"],
            [@"unsafe or missing picker dismissal: " stringByAppendingString:name]);
        if(click) Require([probe[@"operate"][@"pos"] isEqual:@[@38,@84,@1,@1]],
            [@"dismissal selected banner/content instead of Cancel center: " stringByAppendingString:name]);
        Require([probe[@"operate"][@"aid"] isEqual:@"DISMISS"] && [probe[@"before"] isEqual:@"protected_scene"] &&
            probe[@"after"] == NSNull.null && [probe[@"content_denial"] isEqual:@"protected_scene"] &&
            [probe[@"element_denial"] isEqual:@"protected_element_resolution"], @"localized dismissal must retain its exact coordinate-only permit");
        Require((probe[@"query_id"] == NSNull.null || [probe[@"query_id"] length] == 0) &&
            (probe[@"query_text"] == NSNull.null || [probe[@"query_text"] length] == 0), @"localized dismissal cannot resolve a content element");
    }
    Require(PGTestTapCount == 0,@"cancel semantic and policy probes must not inject input");
}
static void DocumentPickerScenarios(NSMutableArray *results)
{
    void (^run)(NSString *, void (^)(NSMutableDictionary *)) = ^(NSString *name, void (^body)(NSMutableDictionary *)) {
        NSMutableDictionary *row = [@{@"name": name, @"passed": @NO} mutableCopy];
        NSMutableDictionary *audit = [NSMutableDictionary dictionary]; row[@"actual"] = audit;
        PGResetTestTransport();
        @try { body(audit); row[@"passed"] = @YES; }
        @catch(NSException *e) { row[@"reason"] = e.reason ?: e.name; }
        [results addObject:row];
    };
    NSString *navigationID = @"FullDocumentManagerViewControllerNavigationBar";
    run(@"document_picker_raw_navigation_identifier_owns_surface", ^(NSMutableDictionary *a) {
        PGHostPublicSnapshot *root = DocumentPublicRoot(navigationID,@"Files",XCUIElementTypeNavigationBar);
        a[@"input"] = SnapshotFields(root);
        PGStepScreen *screen = NavigationScreen(root,@"document-raw-identifier");
        a[@"decision"] = DocumentAudit(screen);
        Require(screen.fixtureSnapshot.outside && [screen.fixtureSnapshot.pageName isEqual:@"Peregrine.SystemDocumentPicker"],
            @"raw platform NavigationBar must establish canonical ownership before type pruning");
        CheckDocumentAudit(a[@"decision"],YES);
        for(PGElementNode *node in screen.nodes)
            if([node.identifier isEqual:navigationID])
                Require(!node.clickable && !node.interactive && !node.scrollable, @"structural navigation evidence must not become a content target");
    });
    run(@"document_picker_navigation_label_is_not_identifier", ^(NSMutableDictionary *a) {
        PGHostPublicSnapshot *root = DocumentPublicRoot(@"app.navigation",navigationID,XCUIElementTypeNavigationBar);
        a[@"input"] = SnapshotFields(root); a[@"decision"] = DocumentAudit(NavigationScreen(root,@"document-label-only"));
        Require(![a[@"decision"][@"input_outside"] boolValue], @"same-named navigation label cannot establish platform ownership");
        CheckDocumentAudit(a[@"decision"],NO);
    });
    run(@"document_picker_navigation_identifier_requires_type_and_exact_match", ^(NSMutableDictionary *a) {
        NSMutableArray *probes = [NSMutableArray array]; a[@"probes"] = probes;
        for(NSNumber *type in @[@(XCUIElementTypeButton),@(XCUIElementTypeStaticText),@(XCUIElementTypeOther)])
        {
            PGHostPublicSnapshot *root = DocumentPublicRoot(navigationID,@"Files",type.integerValue);
            NSDictionary *probe = DocumentAudit(NavigationScreen(root,@"document-wrong-type"));
            [probes addObject:@{@"input": SnapshotFields(root), @"decision": probe}]; CheckDocumentAudit(probe,NO);
        }
        PGHostPublicSnapshot *root = DocumentPublicRoot([navigationID stringByAppendingString:@"Preview"],@"Files",XCUIElementTypeNavigationBar);
        NSDictionary *probe = DocumentAudit(NavigationScreen(root,@"document-near-match"));
        [probes addObject:@{@"input": SnapshotFields(root), @"decision": probe}]; CheckDocumentAudit(probe,NO);
    });
    for(NSString *variant in @[@"zero_size",@"offscreen"])
        run([@"document_picker_raw_navigation_" stringByAppendingString:variant], ^(NSMutableDictionary *a) {
            PGHostPublicSnapshot *root = DocumentPublicRoot(navigationID,@"Files",XCUIElementTypeNavigationBar);
            PGHostPublicSnapshot *bar = root.children.firstObject;
            bar.frame = [variant isEqual:@"zero_size"] ? CGRectMake(0,44,0,0) : CGRectMake(500,44,390,64);
            a[@"input"] = SnapshotFields(root);
            a[@"visibility_limit"] = @"public snapshot has no visible field; only zero-size/offscreen geometry is exercised";
            a[@"decision"] = DocumentAudit(NavigationScreen(root,@"document-unretained-navigation"));
            CheckDocumentAudit(a[@"decision"],NO);
        });
    run(@"document_picker_platform_identifier_namespaces_without_copy", ^(NSMutableDictionary *a) {
        NSMutableArray *probes = [NSMutableArray array]; a[@"probes"] = probes;
        for(NSString *prefix in @[@"com.apple.DocumentsUI.",@"com.apple.DocumentManager.",@"com.apple.DocumentManagerUICore."])
        {
            PGHostPublicSnapshot *marker = Snapshot(XCUIElementTypeStaticText,[prefix stringByAppendingString:@"PickerTitle"],@"",CGRectMake(20,200,200,44),nil);
            PGHostPublicSnapshot *root = Root(@[marker,Button(@"Open document")]);
            NSDictionary *probe = DocumentAudit(NavigationScreen(root,@"document-platform-namespace"));
            [probes addObject:@{@"input": SnapshotFields(root), @"decision": probe}];
            Require([probe[@"input_outside"] boolValue] && [probe[@"input_activity"] isEqual:@"Peregrine.SystemDocumentPicker"], @"platform namespace must be recognized by the real converter");
            CheckDocumentAudit(probe,YES);
        }
    });
    run(@"document_picker_exclusion_cannot_erase_raw_platform_ownership", ^(NSMutableDictionary *a) {
        PGHostPublicSnapshot *root = DocumentPublicRoot(navigationID,@"Files",XCUIElementTypeNavigationBar);
        PGElementExclusion *exclusion = [[PGElementExclusion alloc] initWithNames:@[navigationID]];
        PGStepScreen *screen = NavigationScreenExcluding(root,@"document-excluded-navigation",exclusion);
        a[@"input"] = SnapshotFields(root); a[@"decision"] = DocumentAudit(screen);
        for(PGElementNode *node in screen.nodes) Require(![node.identifier isEqual:navigationID], @"fixture must remove the raw marker from returned nodes");
        Require(screen.fixtureSnapshot.outside && [screen.fixtureSnapshot.pageName isEqual:@"Peregrine.SystemDocumentPicker"], @"exclusion must preserve canonical outside after removing its source node");
        CheckDocumentAudit(a[@"decision"],YES);
    });
    run(@"document_picker_late_navigation_ownership_precedes_node_cap", ^(NSMutableDictionary *a) {
        PGHostPublicSnapshot *root = DocumentPublicRoot(navigationID,@"Files",XCUIElementTypeNavigationBar);
        NSMutableArray *crowded = [NSMutableArray array];
        for(NSUInteger i=0;i<205;i++) [crowded addObject:Button([NSString stringWithFormat:@"Ordinary document capacity action %lu",(unsigned long)i])];
        [crowded addObjectsFromArray:root.children]; root.children = crowded;
        PGStepScreen *screen = NavigationScreen(root,@"document-marker-after-cap");
        a[@"input"] = SnapshotFields(root); a[@"decision"] = DocumentAudit(screen);
        Require(screen.nodes.count == 200, @"fixture must exercise production output capping");
        for(PGElementNode *node in screen.nodes) Require(![node.identifier isEqual:navigationID], @"late structural marker must not be supplied by the capped output");
        Require(screen.fixtureSnapshot.outside, @"node cap must not erase raw ownership"); CheckDocumentAudit(a[@"decision"],YES);
    });
    run(@"document_picker_only_trusted_stub_controller_metadata_is_owner", ^(NSMutableDictionary *a) {
        NSMutableArray *probes = [NSMutableArray array]; a[@"probes"] = probes;
        for(NSString *controller in @[@"UIDocumentPickerViewController",@"FullDocumentManagerViewController",@"DocumentManager.UIDocumentPickerViewController"])
        {
            NSDictionary *probe = DocumentAudit(DocumentNormalizedScreen(@"stub",controller));
            [probes addObject:probe]; CheckDocumentAudit(probe,YES);
        }
    });
    run(@"document_picker_snapshot_activity_and_canonical_names_are_untrusted", ^(NSMutableDictionary *a) {
        NSMutableArray *probes = [NSMutableArray array]; a[@"probes"] = probes;
        for(NSString *source in @[@"snapshot",@"corrected",@"screenshot"])
            for(NSString *activity in @[@"UIDocumentPickerViewController",@"FullDocumentManagerViewController",navigationID,@"Peregrine.SystemDocumentPicker",@"com.apple.DocumentsUI.Picker"])
            {
                NSDictionary *probe = DocumentAudit(DocumentNormalizedScreen(source,activity));
                [probes addObject:probe]; CheckDocumentAudit(probe,NO);
                Require(probe[@"controller_input"] == NSNull.null, @"ordinary activity strings cannot be promoted to controller metadata");
            }
    });
    run(@"document_picker_ordinary_files_browse_and_document_browser_pass", ^(NSMutableDictionary *a) {
        NSMutableArray *probes = [NSMutableArray array]; a[@"probes"] = probes;
        for(NSString *label in @[@"Browse",@"Files",@"浏览",@"Dateien",@"UIDocumentBrowserViewController"])
        {
            PGHostPublicSnapshot *root = DocumentPublicRoot(@"app.navigation",label,XCUIElementTypeNavigationBar);
            root.children = [root.children arrayByAddingObjectsFromArray:@[
                Snapshot(XCUIElementTypeImage,@"clock.fill",@"Recent",CGRectMake(30,700,30,30),nil),
                Snapshot(XCUIElementTypeImage,@"folder.fill.badge.person.crop",@"Shared",CGRectMake(150,700,30,30),nil),
                Snapshot(XCUIElementTypeImage,@"folder.fill",@"Browse",CGRectMake(280,700,30,30),nil)]];
            NSDictionary *probe = DocumentAudit(NavigationScreen(root,@"ordinary-file-browser"));
            [probes addObject:@{@"input": SnapshotFields(root), @"decision": probe}]; CheckDocumentAudit(probe,NO);
        }
        NSDictionary *browser = DocumentAudit(DocumentNormalizedScreen(@"stub",@"UIDocumentBrowserViewController"));
        [probes addObject:browser]; CheckDocumentAudit(browser,NO);
        for(NSString *identifier in @[@"DocumentManager.PickerTitle",@"DocumentManagerUICore.PickerTitle"])
        {
            PGHostPublicSnapshot *root = Root(@[Snapshot(XCUIElementTypeStaticText,identifier,@"Files",CGRectMake(20,200,200,44),nil),Button(@"Open document")]);
            NSDictionary *probe = DocumentAudit(NavigationScreen(root,@"ordinary-internal-module-identifier"));
            [probes addObject:@{@"input": SnapshotFields(root), @"decision": probe}]; CheckDocumentAudit(probe,NO);
        }
    });
    run(@"document_picker_new_business_nodes_do_not_inherit_canonical_marker", ^(NSMutableDictionary *a) {
        PGOutsideGate *gate = [PGOutsideGate new];
        PGExecutionPolicy *policy = [[PGExecutionPolicy alloc] initWithAllowsRestart:NO];
        PGHostPublicSnapshot *root = DocumentPublicRoot(navigationID,@"Files",XCUIElementTypeNavigationBar);
        PGStepScreen *before = NavigationScreen(root,@"document-before-return");
        a[@"before"] = DocumentGateAudit(before,gate,policy); CheckDocumentAudit(a[@"before"],YES);
        PGHostPublicSnapshot *bar = root.children.firstObject; bar.identifier = @"app.navigation"; bar.label = navigationID;
        PGStepScreen *after = NavigationScreen(root,@"business-after-return");
        a[@"after_input"] = SnapshotFields(root); a[@"after"] = DocumentGateAudit(after,gate,policy);
        Require(!after.fixtureSnapshot.outside && ![after.fixtureSnapshot.pageName isEqual:@"Peregrine.SystemDocumentPicker"], @"fresh business conversion must not inherit the previous canonical outside marker");
        CheckDocumentAudit(a[@"after"],NO);
        NSDictionary *fields = [PGObservationTrace fieldsForSnapshot:after.fixtureSnapshot];
        PGStepSnapshot *decoded = [PGObservationTrace snapshotFromFields:fields error:NULL]; a[@"after_snapshot_roundtrip"] = fields;
        Require(decoded != nil && !decoded.outside && ![decoded.pageName isEqual:@"Peregrine.SystemDocumentPicker"], @"snapshot roundtrip must retain the new business ownership");
        a[@"limit"] = @"fresh converter observations and reused gate/policy only; PGStepScreen cache, runner timers and completed return are not executed";
    });
    for(NSString *variant in @[@"observed_cancel",@"duplicate",@"bottom",@"ordinary"])
        run([@"document_picker_cover_return_" stringByAppendingString:variant], ^(NSMutableDictionary *a) {
            NSDictionary *probe = CoverReturnProbe([@"document_" stringByAppendingString:variant]); a[@"decision"] = probe;
            BOOL explicitCancel = [variant isEqual:@"observed_cancel"];
            Require([probe[@"operate"][@"act"] isEqual:explicitCancel ? @"CLICK" : @"SWIPE"], @"only canonical Documents with a unique top corner Cancel may use the localized empty-ID button");
            if(explicitCancel)
            {
                NSDictionary *cancel = [probe[@"snapshot_nodes"] lastObject];
                Require([cancel[@"identifier"] isEqual:@""] && [cancel[@"label"] isEqual:@"取消"], @"Docs fixture must preserve the observed empty ID and localized Cancel label");
                Require([probe[@"operate"][@"pos"] isEqual:@[@38,@84,@1,@1]], @"Docs must dismiss at the unique Cancel center, never banner close/content");
            }
            Require([probe[@"operate"][@"aid"] isEqual:@"DISMISS"] && [probe[@"before"] isEqual:@"protected_scene"] && probe[@"after"] == NSNull.null, @"Docs dismissal must require the exact dedicated permit");
            Require([probe[@"content_denial"] isEqual:@"protected_scene"] && [probe[@"element_denial"] isEqual:@"protected_element_resolution"], @"Docs content and element queries cannot borrow a dismissal permit");
            Require((probe[@"query_id"] == NSNull.null || [probe[@"query_id"] length] == 0) && (probe[@"query_text"] == NSNull.null || [probe[@"query_text"] length] == 0) && [probe[@"injections"] integerValue] == 0, @"Docs return decision must be coordinate-only without injection");
        });
    run(@"document_picker_cancel_semantics_are_exact_localized_and_geometry_bound", ^(NSMutableDictionary *a) {
        DocumentCancelSemantics(a);
    });
}


// Access the real API dynamically so the same scenarios compile against the
// frozen pre-ownership converter. No fallback invents ancestry or validates it.
static id PipelineOwnership(PGElementNode *node)
{
    return [node respondsToSelector:NSSelectorFromString(@"ownership")] ? [node valueForKey:@"ownership"] : nil;
}
static NSDictionary *PipelineOwnershipFields(PGElementNode *node)
{
    id ownership=PipelineOwnership(node);
    return [ownership respondsToSelector:@selector(fields)] ? [ownership valueForKey:@"fields"] : nil;
}
static BOOL PipelineOwnedBy(PGElementNode *node, PGElementNode *owner)
{
    id evidence=PipelineOwnership(node), other=PipelineOwnership(owner); SEL selector=NSSelectorFromString(@"isOwnedBy:");
    return [evidence respondsToSelector:selector] && ((BOOL (*)(id,SEL,id))[evidence methodForSelector:selector])(evidence,selector,other);
}
static PGElementNode *PipelineNode(NSArray *nodes, NSString *identifier)
{
    for(PGElementNode *node in nodes) if([node.identifier isEqual:identifier]) return node;
    return nil;
}
static NSArray *OwnershipTraceRoundtrip(NSArray *nodes)
{
    PGStepSnapshot *snapshot=[PGStepSnapshot new]; snapshot.nodes=nodes;
    NSDictionary *wire=[PGObservationTrace fieldsForSnapshot:snapshot]; NSError *error=nil;
    PGStepSnapshot *decoded=[PGObservationTrace snapshotFromFields:wire error:&error];
    Require(decoded!=nil && error==nil,@"real converted snapshot must decode through production trace");
    Require([[PGObservationTrace fieldsForSnapshot:decoded] isEqual:wire],@"snapshot trace must roundtrip exactly");
    for(NSUInteger i=0;i<nodes.count;i++)
    {
        NSDictionary *fields=PipelineOwnershipFields(nodes[i]);
        Require(fields.count==5 && [fields isEqual:PipelineOwnershipFields(decoded.nodes[i])],@"converter ancestry must survive actual trace encode/decode");
        Require([wire[@"nodes"][i][@"nodeVersion"] isEqual:@6],@"ownership must declare nodeVersion6");
    }
    return decoded.nodes;
}
static NSUInteger OwnershipPipelineScenarios(NSMutableArray *results)
{
    NSUInteger start=results.count;
    void (^run)(NSString *,void (^)(void))=^(NSString *name,void (^body)(void)) {
        @try { body(); [results addObject:@{@"name":[@"ownership_pipeline_" stringByAppendingString:name],@"passed":@YES}]; }
        @catch(NSException *e) { [results addObject:@{@"name":[@"ownership_pipeline_" stringByAppendingString:name],@"passed":@NO,@"reason":e.reason?:e.name}]; }
    };
    NSArray *types=@[@(XCUIElementTypeButton),@(XCUIElementTypeSwitch),@(XCUIElementTypeLink),@(XCUIElementTypeToolbarButton),@(XCUIElementTypeMenuItem)];
    for(NSNumber *type in types) for(NSNumber *enabled in @[@YES,@NO])
        run([NSString stringWithFormat:@"control_%@_enabled_%@",type,enabled],^{
            PGHostPublicSnapshot *text=Snapshot(XCUIElementTypeStaticText,@"caption",@"Continue",CGRectMake(40,320,100,24),nil);
            PGHostPublicSnapshot *image=Snapshot(XCUIElementTypeImage,@"icon",@"",CGRectMake(180,320,32,32),nil);
            PGHostPublicSnapshot *wrapper=Snapshot(XCUIElementTypeOther,@"omitted",@"",CGRectMake(20,300,250,70),@[text,image]);
            PGHostPublicSnapshot *control=Snapshot(type.unsignedIntegerValue,@"owner",@"Continue",CGRectMake(20,300,250,70),@[wrapper]); control.enabled=enabled.boolValue;
            NSArray *nodes=OwnershipTraceRoundtrip(Convert(Root(@[control])));
            PGElementNode *owner=PipelineNode(nodes,@"owner"),*caption=PipelineNode(nodes,@"caption"),*icon=PipelineNode(nodes,@"icon");
            Require(nodes.count==3 && owner && caption && icon,@"all existing semantic nodes must survive");
            Require([PipelineOwnershipFields(owner)[@"path"] isEqual:@"0/0"] && PipelineOwnershipFields(owner)[@"ownerPath"]==NSNull.null,@"owner path must be raw numeric path, not assigned action path");
            Require([PipelineOwnershipFields(caption)[@"path"] isEqual:@"0/0/0/0"] && [PipelineOwnershipFields(icon)[@"path"] isEqual:@"0/0/0/1"],@"omitted wrappers still occupy raw path segments");
            Require(PipelineOwnedBy(caption,owner) && PipelineOwnedBy(icon,owner) && !PipelineOwnedBy(owner,owner),@"actual ancestor, never self, must own both descendants");
            Require(!caption.clickable && !caption.interactive && icon.clickable && owner.clickable,@"ownership cannot rewrite clickability or semantics");
            Require([owner.enabled isEqual:enabled] && [caption.enabled isEqual:enabled] && [icon.enabled isEqual:enabled],@"disabled inheritance must remain intact");
        });
    run(@"nearest_nested_control",^{
        PGHostPublicSnapshot *text=Snapshot(XCUIElementTypeStaticText,@"caption",@"Go",CGRectMake(40,320,60,20),nil);
        PGHostPublicSnapshot *inner=Snapshot(XCUIElementTypeLink,@"inner",@"Go",CGRectMake(30,310,150,40),@[text]);
        PGHostPublicSnapshot *outer=Snapshot(XCUIElementTypeButton,@"outer",@"Open",CGRectMake(20,300,250,70),@[inner]);
        NSArray *nodes=OwnershipTraceRoundtrip(Convert(Root(@[outer])));
        Require(PipelineOwnedBy(PipelineNode(nodes,@"caption"),PipelineNode(nodes,@"inner")) && !PipelineOwnedBy(PipelineNode(nodes,@"caption"),PipelineNode(nodes,@"outer")),@"nearest raw control must be the sole owner");
        Require(PipelineOwnedBy(PipelineNode(nodes,@"inner"),PipelineNode(nodes,@"outer")),@"nested control keeps its own ancestor");
    });
    for(NSString *kind in @[@"Other",@"Cell",@"Image"])
        run([@"nonowner_" stringByAppendingString:kind],^{
            XCUIElementType type=[kind isEqual:@"Cell"]?XCUIElementTypeCell:([kind isEqual:@"Image"]?XCUIElementTypeImage:XCUIElementTypeOther);
            PGHostPublicSnapshot *text=Snapshot(XCUIElementTypeStaticText,@"caption",@"Body",CGRectMake(40,320,100,24),nil);
            NSArray *nodes=OwnershipTraceRoundtrip(Convert(Root(@[Snapshot(type,@"wrapper",@"",CGRectMake(20,300,250,70),@[text])])));
            Require(PipelineOwnershipFields(PipelineNode(nodes,@"caption"))[@"ownerPath"]==NSNull.null,@"container/cell/image type cannot prove a semantic tappable owner");
        });
    run(@"overlap_is_not_ancestry",^{
        PGHostPublicSnapshot *owner=Snapshot(XCUIElementTypeButton,@"owner",@"Open",CGRectMake(20,300,250,70),nil);
        PGHostPublicSnapshot *sibling=Snapshot(XCUIElementTypeStaticText,@"caption",@"Body",CGRectMake(40,320,100,24),nil);
        NSArray *nodes=OwnershipTraceRoundtrip(Convert(Root(@[owner,sibling])));
        Require(!PipelineOwnedBy(PipelineNode(nodes,@"caption"),PipelineNode(nodes,@"owner")) && PipelineOwnershipFields(PipelineNode(nodes,@"caption"))[@"ownerPath"]==NSNull.null,@"geometric containment of a sibling is not ownership");
    });
    run(@"omitted_control_retains_raw_owner",^{
        PGHostPublicSnapshot *text=Snapshot(XCUIElementTypeStaticText,@"caption",@"Body",CGRectMake(40,320,100,24),nil);
        NSArray *nodes=OwnershipTraceRoundtrip(Convert(Root(@[Snapshot(XCUIElementTypeButton,@"omitted",@"",CGRectMake(0,0,390,844),@[text])])));
        Require(nodes.count==1 && [PipelineOwnershipFields(nodes[0])[@"ownerPath"] isEqual:@"0/0"],@"frame-pruned owner must remain as raw ancestry evidence");
    });
    run(@"raw_indices_before_prune",^{
        PGHostPublicSnapshot *pruned=Snapshot(XCUIElementTypeOther,@"pruned",@"",CGRectZero,nil);
        NSArray *nodes=OwnershipTraceRoundtrip(Convert(Root(@[pruned,pruned,Button(@"Next")])));
        Require([PipelineOwnershipFields(nodes[0])[@"path"] isEqual:@"0/2"],@"pruned sibling indices must not be renumbered");
    });
    run(@"generation_per_raw_read",^{
        PGHostPublicSnapshot *root=Root(@[Snapshot(XCUIElementTypeButton,@"owner",@"Open",CGRectMake(20,300,250,70),@[Snapshot(XCUIElementTypeStaticText,@"caption",@"Go",CGRectMake(40,320,100,24),nil)])]);
        NSArray *first=OwnershipTraceRoundtrip(Convert(root)),*second=OwnershipTraceRoundtrip(Convert(root));
        Require(![PipelineOwnershipFields(first[0])[@"generation"] isEqual:PipelineOwnershipFields(second[0])[@"generation"]],@"even equal raw trees from separate reads require distinct generations");
        Require([PGElementNode fingerprintOfNodes:first]==[PGElementNode fingerprintOfNodes:second],@"opaque generation must not change structure fingerprints");
        Require(!PipelineOwnedBy(PipelineNode(first,@"caption"),PipelineNode(second,@"owner")),@"stale owner from another read must fail");
    });
    run(@"cap_does_not_renumber_raw_paths",^{
        NSMutableArray *raw=[NSMutableArray new];
        for(NSUInteger i=0;i<205;i++) [raw addObject:Snapshot(XCUIElementTypeButton,[NSString stringWithFormat:@"b%lu",(unsigned long)i],@"Open",CGRectMake(20,300,250,70),nil)];
        NSArray *nodes=OwnershipTraceRoundtrip(Convert(Root(raw)));
        Require(nodes.count==200 && [PipelineOwnershipFields(nodes.lastObject)[@"path"] isEqual:@"0/199"],@"ownership must stay attached through the existing cap");
    });
    run(@"pixel_hole_drops_source_identity",^{
        PGElementNode *source=Convert(Root(@[Button(@"Next")])).firstObject;
        Require(PipelineOwnership(source)!=nil,@"hole fixture must start with real source ancestry");
        source.rect=(PGElementRect){100,100,80,80};
        NSArray *merged=[PGSnapshotTree nodesByAddingHoles:@[source] toSnapshotNodes:@[] pixelSize:CGSizeMake(780,1688) screenSize:CGSizeMake(390,844)];
        Require(merged.count==1 && PipelineOwnership(merged[0])==nil,@"coordinate pixel hole copy must drop stale raw ownership");
        NSArray *retained=Convert(Root(@[Button(@"Next")])); id evidence=PipelineOwnership(retained[0]);
        NSArray *combined=[PGSnapshotTree nodesByAddingHoles:@[source] toSnapshotNodes:retained pixelSize:CGSizeMake(780,1688) screenSize:CGSizeMake(390,844)];
        Require(combined.count==2 && PipelineOwnership(combined[0])==evidence && PipelineOwnership(combined[1])==nil,@"retained snapshot keeps identity while new hole has none");
    });
    return results.count-start;
}

#include "node_ownership_consumer_scenarios.h"
#include "affordance_snapshot_scenarios.h"

int main(void)
{
    @autoreleasepool {
        NSMutableArray *results = [NSMutableArray array];
        for(NSNumber *tabs in @[@NO, @YES])
        {
            NSMutableDictionary *row = [@{@"name": tabs.boolValue ? @"navigation_tabs_shell_302_production_chain" : @"photos_loading_shell_278_production_chain", @"passed": @NO} mutableCopy];
            @try {
                NSDictionary *a = NavigationBaseline(tabs.boolValue); row[@"actual"] = a;
                Require([a[@"decision_action"] integerValue] == PGOverlayActionOperate && [a[@"decision_operate"][@"act"] isEqual:@"WAIT"], @"production chain must WAIT on navigation-only public snapshot; old chain returns None");
                Require([a[@"protected_scene"] boolValue] && [a[@"ordinary_click_denial"] isEqual:@"protected_scene"], @"navigation shell permitted ordinary content CLICK");
                row[@"passed"] = @YES;
            } @catch(NSException *e) { row[@"reason"] = e.reason ?: e.name; }
            [results addObject:row];
        }
        BOOL baselineOnly = NSProcessInfo.processInfo.environment[@"PEREGRINE_NAVIGATION_BASELINE_ONLY"].boolValue;
        NSUInteger ownershipCount=0, ownershipConsumerCount=0, affordanceCount=0;
        if(!baselineOnly) {
        void (^scenario)(NSString *, PGHostPublicSnapshot *, NSError *, BOOL, void (^)(NSDictionary *)) =
        ^(NSString *name, PGHostPublicSnapshot *root, NSError *error, BOOL throws, void (^verify)(NSDictionary *)) {
            NSMutableDictionary *row = [@{@"name": name, @"passed": @NO} mutableCopy];
            @try { row[@"actual"] = Probe(root, error, throws); verify(row[@"actual"]); row[@"passed"] = @YES; }
            @catch(NSException *e) { row[@"reason"] = e.reason ?: e.name; }
            [results addObject:row];
        };
        for(NSString *label in @[@"照片", @"Fotos", @""])
            scenario([@"platform_marker_localization_" stringByAppendingString:label.length ? label : @"no_label"], Root(@[PlatformMarker(label), Button(@"OK")]), nil, NO, ^(NSDictionary *a) {
                Check(a, NO, YES, YES);
                Require([a[@"page"] isEqual:@"Peregrine.SystemPhotosPicker"], @"converter must emit canonical picker activity");
                Require([a[@"nodes"][0][@"identifier"] isEqual:@"PickerOnboardingHeaderViewIcon"] && [a[@"nodes"][0][@"label"] isEqual:label], @"real snapshot identifier/label conversion lost");
            });
        scenario(@"photosui_identifier_without_label_or_sheet", Root(@[Snapshot(XCUIElementTypeButton, @"com.apple.PhotosUI.Select", nil, CGRectMake(20, 100, 120, 44), nil)]), nil, NO, ^(NSDictionary *a) { Check(a, NO, YES, YES); });
        PGHostPublicSnapshot *deep = PlatformMarker(@"");
        // root depth 0, 29 non-useful containers, marker at the supported depth 30.
        for(NSUInteger i = 0; i < 29; i++) deep = Snapshot(XCUIElementTypeOther, @"container", @"", CGRectMake(0, 0, 390, 844), @[deep]);
        scenario(@"platform_marker_at_depth_30", Root(@[deep, Button(@"OK")]), nil, NO, ^(NSDictionary *a) { Check(a, NO, YES, YES); Require([a[@"nodes"] count] == 2, @"deep traversal must retain useful descendants, not containers"); });
        NSMutableArray *crowded = [NSMutableArray array];
        for(NSUInteger i = 0; i < 230; i++) [crowded addObject:Button([NSString stringWithFormat:@"item %lu", (unsigned long)i])];
        [crowded addObject:Snapshot(XCUIElementTypeStaticText, @"PickerOnboardingHeaderViewTitle", @"Fotos", CGRectMake(20, 100, 200, 44), nil)];
        scenario(@"late_marker_detected_before_200_interactive_node_cap", Root(crowded), nil, NO, ^(NSDictionary *a) {
            Check(a, NO, YES, YES); Require([a[@"nodes"] count] == 200, @"interactive node cap not exercised");
            for(NSDictionary *n in a[@"nodes"]) Require(![n[@"identifier"] hasPrefix:@"PickerOnboardingHeaderView"], @"fixture must prune the late static marker but preserve canonical outside evidence");
            Require([a[@"page"] isEqual:@"Peregrine.SystemPhotosPicker"], @"pruning erased canonical picker ownership");
        });
        NSMutableArray *textHeavy = [NSMutableArray array];
        for(NSUInteger i = 0; i < 220; i++) [textHeavy addObject:Snapshot(XCUIElementTypeStaticText, @"app.caption", @"caption", CGRectMake(20, 100, 100, 24), nil)];
        [textHeavy addObject:PlatformMarker(@"")];
        scenario(@"text_budget_keeps_late_interactive_marker", Root(textHeavy), nil, NO, ^(NSDictionary *a) { Check(a, NO, YES, YES); Require([a[@"nodes"] count] == 1 && [a[@"nodes"][0][@"identifier"] isEqual:@"PickerOnboardingHeaderViewIcon"], @"post-conversion budget must keep interactive marker"); });
        for(NSString *label in @[@"照片 选择照片", @"Fotos Galerie Choose photo"])
            scenario([@"ordinary_app_photo_copy_" stringByAppendingString:label], Root(@[Button(label)]), nil, NO, ^(NSDictionary *a) { Check(a, NO, NO, NO); });
        PGHostPublicSnapshot *words = Button(@"PickerOnboardingHeaderViewIcon com.apple.PhotosUI.Select");
        words.value = @"PHPickerViewController";
        scenario(@"platform_words_in_label_and_value_are_not_identity", Root(@[words]), nil, NO, ^(NSDictionary *a) { Check(a, NO, NO, NO); Require([a[@"nodes"][0][@"value"] isEqual:@"PHPickerViewController"], @"value conversion not exercised"); });
        // Strict known-risk negatives: these are NAVIGATION TITLES, never actual
        // controller metadata. Do not turn failures into expected failures.
        NSArray *navigation = @[@[@"", @"PHPickerViewController"], @[@"PhotosUI.PUPhotoPickerRemoteViewController", @"Photos"], @[@"", @"com.apple.PhotosUI.Help"], @[@"", @"Peregrine.SystemPhotosPicker"]];
        for(NSUInteger i = 0; i < navigation.count; i++)
            scenario([NSString stringWithFormat:@"navigation_title_is_not_controller_%lu", (unsigned long)i + 1], Root(@[Snapshot(XCUIElementTypeNavigationBar, navigation[i][0], navigation[i][1], CGRectMake(0, 44, 390, 44), nil), Button(@"Choose photo")]), nil, NO, ^(NSDictionary *a) { Check(a, NO, NO, NO); });
        scenario(@"nil_snapshot_without_error_is_unreadable", nil, nil, NO, ^(NSDictionary *a) { Check(a, YES, NO, NO); Require([a[@"failure"][@"reason"] isEqual:@"snapshot nil"], @"nil snapshot reason missing"); });
        NSError *readError = [NSError errorWithDomain:@"HostSnapshot" code:7 userInfo:@{NSLocalizedDescriptionKey: @"host root snapshot unavailable"}];
        scenario(@"nil_snapshot_preserves_read_error", nil, readError, NO, ^(NSDictionary *a) { Check(a, YES, NO, NO); Require([a[@"failure"][@"reason"] isEqual:readError.localizedDescription], @"snapshot error detail lost"); });
        scenario(@"snapshot_boundary_exception_is_unreadable", nil, nil, YES, ^(NSDictionary *a) { Check(a, YES, NO, NO); Require([a[@"failure"][@"name"] isEqual:@"SnapshotReadFailure"], @"transport exception swallowed"); });
        for(NSNumber *ratio in @[@0.55, @0.549, @1.0])
            scenario([NSString stringWithFormat:@"sheet_height_ratio_%@", ratio], Root(@[Snapshot(XCUIElementTypeSheet, @"", @"", CGRectMake(0, 844 * (1 - ratio.doubleValue), 390, 844 * ratio.doubleValue), @[Button(@"Continue")])]), nil, NO, ^(NSDictionary *a) { Check(a, NO, ratio.doubleValue >= 0.55, NO); });
        scenario(@"no_sheet_photo_explanation_is_ordinary_without_platform_identity", Root(@[Snapshot(XCUIElementTypeOther, @"app.explanation", @"照片 Fotos", CGRectMake(0, 0, 390, 844), @[Button(@"Choose photo")])]), nil, NO, ^(NSDictionary *a) { Check(a, NO, NO, NO); });
        PGHostPublicSnapshot *offscreen = PlatformMarker(@""); offscreen.frame = CGRectMake(500, 100, 38, 38);
        scenario(@"offscreen_platform_marker_filtered_by_geometry", Root(@[offscreen, Button(@"Photos")]), nil, NO, ^(NSDictionary *a) { Check(a, NO, NO, NO); Require([a[@"nodes"] count] == 1, @"offscreen marker was retained"); });
        PGHostPublicSnapshot *tiny = PlatformMarker(@""); tiny.frame = CGRectMake(20, 100, 7, 7);
        scenario(@"tiny_platform_marker_filtered_by_geometry", Root(@[tiny, Button(@"Fotos")]), nil, NO, ^(NSDictionary *a) { Check(a, NO, NO, NO); Require([a[@"nodes"] count] == 1, @"tiny marker was retained"); });
        PGHostPublicSnapshot *field = Snapshot(XCUIElementTypeTextField, @"app.number", nil, CGRectMake(20.8, 120.5, 160.9, 44.2), nil); field.value = @42;
        scenario(@"public_fields_convert_to_real_node_types_values_and_paths", Root(@[Snapshot(XCUIElementTypeOther, @"wrapper", @"", CGRectMake(0, 0, 390, 844), @[field]), Snapshot(XCUIElementTypeScrollView, @"app.scroll", @"", CGRectMake(0, 200, 390, 500), nil)]), nil, NO, ^(NSDictionary *a) {
            Check(a, NO, NO, NO); NSArray *n = a[@"nodes"];
            Require(n.count == 2 && [n[0][@"type"] isEqual:@"TextField"] && [n[0][@"value"] isEqual:@"42"] && [n[0][@"label"] isEqual:@""], @"public fields were not converted by actual nodeFromSnapshot");
            Require([n[0][@"rect"] isEqual:@[@20, @120, @160, @44]] && [n[0][@"interactive"] boolValue] && ![n[0][@"clickable"] boolValue], @"text entry geometry/semantics lost");
            Require([n[1][@"scrollable"] boolValue] && [n[0][@"path"] length] > 0 && [n[1][@"path"] length] > 0, @"real assignPaths/scroll conversion missing");
        });
        NSMutableDictionary *sourceContrast = [@{@"name": @"independent_gate_controller_trust_by_source", @"passed": @NO} mutableCopy];
        NSMutableArray *probes = [NSMutableArray array]; sourceContrast[@"actual"] = probes;
        @try {
            for(NSString *activity in @[@"PHPickerViewController", @"PhotosUI.PUPhotoPickerRemoteViewController", @"com.apple.PhotosUI.Help", @"Peregrine.SystemPhotosPicker"])
                for(NSString *source in @[@"stub", @"snapshot", @"corrected", @"screenshot"])
                    [probes addObject:GateSourceProbe(source, activity)];
            for(NSDictionary *a in probes)
            {
                BOOL stub = [a[@"source"] isEqual:@"stub"];
                Require([a[@"picker"] boolValue] == stub && [a[@"gate_action"] integerValue] == (stub ? PGOverlayActionForeground : PGOverlayActionNone), @"only stub controller metadata may establish ownership from these same-named activities");
                Require([a[@"gate_outside"] boolValue] == stub && [a[@"policy_protected"] boolValue] == stub, @"source-specific outside protection disagrees with gate output");
                Require(a[@"gate_operate"] == NSNull.null && [a[@"injections"] integerValue] == 0, @"gate must not click protected content");
                if(stub)
                {
                    Require([a[@"ordinary_click_denial"] isEqual:@"protected_scene"] && [a[@"ordinary_after_permit_denial"] isEqual:@"protected_scene"], @"stub controller allowed ordinary click");
                    Require([a[@"return_before_permit_denial"] isEqual:@"protected_scene"] && a[@"return_after_permit_denial"] == NSNull.null, @"stub controller must allow only explicitly authorized return");
                }
                else Require(a[@"ordinary_click_denial"] == NSNull.null && a[@"picker_controller_input"] == NSNull.null, @"ordinary title was treated as trusted controller metadata");
            }
            sourceContrast[@"passed"] = @YES;
        } @catch(NSException *e) { sourceContrast[@"reason"] = e.reason ?: e.name; }
        [results addObject:sourceContrast];
        for(NSString *variant in @[@"observed_cancel", @"localized", @"missing", @"label_only", @"ordinary", @"failed", @"different_cover", @"duplicate", @"offscreen", @"bottom", @"hidden", @"nonbutton", @"disabled", @"giant", @"nil"])
        {
            NSMutableDictionary *row = [@{@"name": [@"cover_return_" stringByAppendingString:variant], @"passed": @NO} mutableCopy];
            @try
            {
                NSDictionary *a = CoverReturnProbe(variant); row[@"actual"] = a;
                BOOL cancel = [@[@"observed_cancel", @"localized"] containsObject:variant];
                Require([a[@"operate"][@"act"] isEqual:cancel ? @"CLICK" : @"SWIPE"], @"confirmed photos picker must prefer its unique top Cancel; uncertain evidence must retain swipe fallback");
                if(cancel) Require([a[@"operate"][@"pos"] isEqual:@[@38,@84,@1,@1]], @"must tap center of explicit Cancel, never banner close or photo content");
                Require([a[@"operate"][@"aid"] isEqual:@"DISMISS"], @"return needs dedicated dismissal identity");
                Require([a[@"before"] isEqual:@"protected_scene"] && a[@"after"] == NSNull.null, @"cover return requires exact dedicated permit");
                Require([a[@"content_denial"] isEqual:@"protected_scene"] && [a[@"element_denial"] isEqual:@"protected_element_resolution"], @"content and element resolution cannot borrow the permit");
                Require((a[@"query_id"] == NSNull.null || [a[@"query_id"] length] == 0) && (a[@"query_text"] == NSNull.null || [a[@"query_text"] length] == 0) && [a[@"injections"] integerValue] == 0, @"cover decision must remain coordinate-only and must not inject while deciding");
                row[@"passed"] = @YES;
            }
            @catch(NSException *e) { row[@"reason"] = e.reason ?: e.name; }
            [results addObject:row];
        }
        NavigationScenarios(results);
        EnabledScenarios(results);
        for(NSString *kind in @[@"button",@"nonclipping_parent",@"viewport_edge"])
        {
            NSMutableDictionary *row=[@{@"name":[@"visibility_snapshot_unknown_" stringByAppendingString:kind],@"passed":@NO} mutableCopy];
            @try {
                PGHostPublicSnapshot *button=Button(@"Open details");
                if([kind isEqual:@"viewport_edge"]) button.frame=CGRectMake(350,120,70,44);
                PGHostPublicSnapshot *root=Root(@[button]);
                if([kind isEqual:@"nonclipping_parent"])
                    root=Root(@[Snapshot(XCUIElementTypeOther,@"wrapper",@"",CGRectMake(-400,0,100,100),@[button])]);
                NSArray *nodes=Convert(root); PGElementNode *node=nodes.firstObject;
                id evidence=[node respondsToSelector:NSSelectorFromString(@"visibility")] ? [node valueForKey:@"visibility"] : nil;
                NSDictionary *fields=[evidence respondsToSelector:@selector(fields)] ? [evidence performSelector:@selector(fields)] : nil;
                Require(nodes.count==1 && [fields[@"basis"] isEqual:@"public_snapshot"] && [fields[@"state"] isEqual:@"unknown"],
                    @"real public converter must explicitly report unknown: frame, parent and viewport position do not prove occlusion");
                Require([PGActionFilter includeNode:node kind:PGActionFilterEnabled visits:0],@"unknown controls must not disappear");
                row[@"passed"]=@YES;
            } @catch(NSException *e) { row[@"reason"]=e.reason?:e.name; }
            [results addObject:row];
        }
        DocumentPickerScenarios(results);
        ownershipCount=OwnershipPipelineScenarios(results);
        ownershipConsumerCount=OwnershipConsumerScenarios(results);
        affordanceCount=AffordanceSnapshotScenarios(results);
        }
        BOOL passed = YES; for(NSDictionary *row in results) if(![row[@"passed"] boolValue]) passed = NO;
        NSDictionary *report = @{@"passed": @(passed), @"scenarios": results,
            @"fixture_provenance": @"host constructed public XCUI snapshot trees; no historical device captures",
            @"production_chain": @[@"PGSnapshotTree.nodesFromApplication", @"PGSystemPicker", @"PGOutsideGate", @"PGOverlayGate", @"PGImageGate", @"PGTransitionGate (when available)", @"PGExecutionPolicy", @"PGOperate command parser", @"PGCaseSchedule"],
            @"converter_scenarios": @(baselineOnly ? 0 : 24), @"independent_gate_source_probes": @(baselineOnly ? 0 : 16),
            @"navigation_scenarios": @(baselineOnly ? 2 : 89), @"enabled_scenarios": @(baselineOnly ? 0 : results.count - 146 - ownershipCount - ownershipConsumerCount - affordanceCount),
            @"affordance_scenarios": @(affordanceCount),
            @"ownership_consumer_scenarios": @(ownershipConsumerCount), @"ownership_scenarios": @(ownershipCount), @"document_picker_scenarios": @(baselineOnly ? 0 : 17), @"baseline_only": @(baselineOnly),
            @"limits": @[@"Public XCUIElementSnapshot has no visible read; geometry-retained nodes become visible=YES. Hidden upstream filtering is NOT verified.",
                @"Normalized 278/302 fixtures reconstruct public trees; their NavigationBar ancestry is constructed, not historical raw capture.",
                @"Noninteractive text-only body without scroll may be conservatively held. Non-scroll pages with only top-band Button/Link controls may also be conservatively held. Original upstream visibility is not verified here.",
                @"PGStepScreen is a property carrier. Policy handoffs are explicit host calls; production capture/cache, runner cover timers, device execution and return completion are NOT verified."]};
        NSData *data = [NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingSortedKeys error:NULL];
        if(data) { fwrite(data.bytes, 1, data.length, stdout); fputc('\n', stdout); }
        return passed ? 0 : 1;
    }
}
