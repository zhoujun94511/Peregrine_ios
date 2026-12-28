// Host-only acquisition boundaries. The linked PGStepScreen.m implements every
// capture, early return, exception, cache admission, reuse and discard decision.
// No device, network, Stub implementation, report parser or PGTestRun is linked.
// PGEventLog is an in-memory event sink: this does not test disk serialization.
#import "PGStepScreen.h"
#import "PGScreenGrab.h"
#import "PGSnapshotTree.h"
#import "PGOperateChoice.h"
#import "PGExclusionCover.h"
#import "PGVisualControlEvidence.h"
#import "PGEventLog.h"
#import <stdio.h>
#if __has_include("PGSnapshotStructure.h")
#import "PGSnapshotStructure.h"
#endif

static NSString *snapshotMode;
static id stubTree;
static BOOL screenshotThrows;
static NSUInteger snapshotCalls, segmentCalls, treeCalls;
static NSException *injectedException;
static NSMutableArray *capturedEvents;
static BOOL structureReported;
static BOOL structureTracing;
static NSUInteger structureRequests;

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wincomplete-implementation"
@implementation XCUIElement
@end
@implementation XCUIApplication
@end
@implementation PGEventLog
- (PGObservationTrace *)observationTrace { return structureTracing ? (PGObservationTrace *)(id)self : nil; }
- (void)recordScreen:(PGStepScreen *)screen stage:(NSString *)stage uptime:(NSTimeInterval)uptime {}
- (void)recordSnapshot:(PGStepSnapshot *)snapshot screen:(PGStepScreen *)screen reused:(BOOL)reused uptime:(NSTimeInterval)uptime {}
- (NSTimeInterval)currentUptime { return NSProcessInfo.processInfo.systemUptime; }
- (void)recordEventType:(NSString *)type fields:(NSDictionary *)fields
{ [capturedEvents addObject:@{@"event_type":type,@"fields":[fields copy]}]; }
- (void)traceKind:(NSString *)kind payload:(NSDictionary *)payload {}
@end

static PGElementNode *Node(BOOL clickable)
{
    PGElementNode *node=[PGElementNode new];
    node.type=clickable?@"Other":@"StaticText";
    node.label=@"fixture";node.identifier=@"fixture";
    node.rect=(PGElementRect){10,10,50,40};
    node.enabled=@YES;node.visible=YES;node.clickable=clickable;
    node.children=@[];
    return node;
}
@implementation PGScreenGrab
+ (UIImage *)uprightScreenshotOfApplication:(XCUIApplication *)app
{
    if(screenshotThrows)
    {
        injectedException=[NSException exceptionWithName:@"CaptureScreenshotFailure" reason:@"source capture screenshot boundary threw" userInfo:nil];
        @throw injectedException;
    }
    return nil; // Image decoding itself is the next scripted boundary.
}
+ (NSData *)grayDataFromImage:(UIImage *)image width:(NSInteger *)width height:(NSInteger *)height
{ *width=100;*height=100;return [NSMutableData dataWithLength:10000]; }
+ (uint64_t)hashGray:(const uint8_t *)bytes width:(NSInteger)width height:(NSInteger)height { return 123; }
+ (NSArray *)nodesFromGray:(const uint8_t *)gray width:(NSInteger)width height:(NSInteger)height segmentation:(PGSegmentation *)segmentation
{ segmentCalls++;return @[Node(YES)]; }
@end
@implementation PGSnapshotTree
+ (NSArray *)nodesFromApplication:(XCUIApplication *)app pageName:(NSString **)page outsideApp:(BOOL *)outside navigationOnly:(BOOL *)navigation bodyAvailable:(BOOL *)body exclusion:(PGElementExclusion *)exclusion bodyTextPaths:(NSArray **)paths structure:(PGSnapshotStructure * __strong *)structure
{
    // Default legacy fixtures supply no raw structure. Opt-in lifetime tests
    // below provide a constructed independent public record, not an inferred
    // container for Node(). The real converter is covered by its own harness.
    if(structure) *structure=nil;
    if(structure) structureRequests++;
    Class valueClass=NSClassFromString(@"PGSnapshotStructure");
    if(structure && structureReported && valueClass!=Nil)
    {
        NSString *generation=NSUUID.UUID.UUIDString;
        if([snapshotMode isEqual:@"throw"])
            *structure=[valueClass unavailableWithGeneration:generation reason:@"transport_error"];
        else *structure=[valueClass structureFromFields:@{@"version":@1,@"basis":@"public_snapshot",
            @"generation":generation,@"status":@"complete",@"reasons":@[],@"nodes":@[
                @{@"path":@"0",@"parent":NSNull.null,@"elementType":@0,@"frame":@[@0,@0,@100,@100],@"enabled":@YES,@"childCount":@0}]}];
    }
    return [self nodesFromApplication:app pageName:page outsideApp:outside navigationOnly:navigation
        bodyAvailable:body exclusion:exclusion bodyTextPaths:paths];
}
+ (NSArray *)nodesFromApplication:(XCUIApplication *)app pageName:(NSString **)page outsideApp:(BOOL *)outside navigationOnly:(BOOL *)navigation bodyAvailable:(BOOL *)body exclusion:(PGElementExclusion *)exclusion bodyTextPaths:(NSArray **)paths
{
    // This scripted acquisition boundary has no original ancestry. Preserve
    // nil rather than inventing body ownership for existing capture scenarios.
    if(paths) *paths=nil;
    return [self nodesFromApplication:app pageName:page outsideApp:outside navigationOnly:navigation bodyAvailable:body exclusion:exclusion];
}
+ (NSArray *)nodesFromApplication:(XCUIApplication *)app pageName:(NSString **)page outsideApp:(BOOL *)outside navigationOnly:(BOOL *)navigation bodyAvailable:(BOOL *)body exclusion:(PGElementExclusion *)exclusion
{
    snapshotCalls++;
    if([snapshotMode isEqual:@"throw"])
    {
        injectedException=[NSException exceptionWithName:@"CaptureSnapshotFailure" reason:@"source capture snapshot boundary threw" userInfo:nil];
        @throw injectedException;
    }
    if([snapshotMode isEqual:@"nil"]) return nil;
    if([snapshotMode isEqual:@"empty"]) return @[];
    *page=@"fixture";*body=YES;
    if([snapshotMode isEqual:@"outside"]) *outside=YES;
    return @[Node([snapshotMode isEqual:@"interactive"])];
}
+ (NSArray *)pixelNodes:(NSArray *)pixels avoidingDisabledInSnapshotNodes:(NSArray *)nodes pixelSize:(CGSize)pixelSize screenSize:(CGSize)screenSize { return pixels; }
+ (NSArray *)nodesByAddingHoles:(NSArray *)holes toSnapshotNodes:(NSArray *)nodes pixelSize:(CGSize)pixelSize screenSize:(CGSize)screenSize { return nodes; }
+ (NSDictionary *)enabledCountsInNodes:(NSArray *)nodes { return @{}; }
@end
// Pixel-based promotion is not under test. Identity is valid for the uniform
// gray fixture above, which supplies no filled-control visual evidence.
@implementation PGVisualControlEvidence
+ (NSArray *)nodes:(NSArray *)nodes gray:(NSData *)gray width:(NSInteger)width height:(NSInteger)height screenSize:(CGSize)screenSize promoted:(NSUInteger *)promoted { return nodes; }
@end
// Script only the tree request result, retaining the real node parser below.
@implementation PGOperateChoice
+ (NSArray *)treeFromClient:(PGStubClient *)client port:(NSInteger)port { treeCalls++;return stubTree; }
+ (NSArray *)treeFromClient:(PGStubClient *)client port:(NSInteger)port error:(NSError **)outError
{ if(outError != NULL) *outError = nil; return [self treeFromClient:client port:port]; }
+ (NSString *)activityInNodes:(NSArray *)nodes { return nil; }
@end
@implementation PGExclusionCover
+ (NSArray *)coversForExclusion:(PGElementExclusion *)exclusion inApplication:(XCUIApplication *)app pixelSize:(CGSize)pixelSize screenSize:(CGSize)screenSize { return @[]; }
@end
#pragma clang diagnostic pop

static void Reset(void)
{
    snapshotMode=@"static";stubTree=nil;screenshotThrows=NO;structureReported=NO;structureTracing=NO;structureRequests=0;
    snapshotCalls=segmentCalls=treeCalls=0;injectedException=nil;
}
static NSDictionary *Capture(PGStepScreen *screen,NSString *mode)
{
    capturedEvents=[NSMutableArray new];
    XCUIApplication *app=[XCUIApplication new];app.frame=CGRectMake(0,0,100,100);
    NSException *escaped=nil;
    @try
    {
        [screen captureInApplication:app stubAlive:[mode isEqual:@"stub"] client:nil port:0
            snapshotMode:[mode isEqual:@"snapshot"] correctClicks:[mode isEqual:@"combined"] segmentation:nil];
    }
    @catch(NSException *exception) { escaped=exception; }
    PGStepSnapshot *snapshot=screen.capturedSnapshot;
    id structure=[screen respondsToSelector:NSSelectorFromString(@"snapshotStructure")] ? [screen valueForKey:@"snapshotStructure"] : nil;
    id snapshotStructure=[snapshot respondsToSelector:NSSelectorFromString(@"structure")] ? [snapshot valueForKey:@"structure"] : nil;
    return @{@"observation_id":screen.observationID?:@"",@"source":screen.source?:@"",
        @"structure":[structure respondsToSelector:@selector(fields)] ? [structure performSelector:@selector(fields)] : NSNull.null,
        @"snapshot_structure":[snapshotStructure respondsToSelector:@selector(fields)] ? [snapshotStructure performSelector:@selector(fields)] : NSNull.null,
        @"node_count":@(screen.nodes.count),@"hierarchy_unread":@(screen.hierarchyUnread),
        @"use_points":@(screen.usePoints),
        @"tree_integrity":[screen respondsToSelector:NSSelectorFromString(@"treeIntegrity")] ?
            ([[screen valueForKey:@"treeIntegrity"] performSelector:@selector(fields)] ?: NSNull.null) : NSNull.null,
        @"snapshot_acquired":@(snapshot!=nil),@"snapshot_node_count":@(snapshot.nodes.count),
        @"snapshot_failure":snapshot.failure?:NSNull.null,
        @"exception_name":escaped.name?:NSNull.null,@"exception_reason":escaped.reason?:NSNull.null,
        @"same_injected_exception":@(escaped!=nil && escaped==injectedException),
        @"snapshot_calls":@(snapshotCalls),@"segment_calls":@(segmentCalls),@"tree_calls":@(treeCalls),
        @"structure_requests":@(structureRequests),
        @"events":[capturedEvents copy]};
}
static PGStepScreen *Screen(void)
{ PGStepScreen *screen=[PGStepScreen new];screen.eventLog=[PGEventLog new];return screen; }
static NSArray *ValidStubTree(void)
{
    return @[@{@"elem_info":@{@"type":@"Button",@"visible":@YES,@"enabled":@YES,@"clickable":@YES,
        @"rect":@{@"left":@10,@"top":@10,@"width":@50,@"height":@40}},@"children":@[]}];
}
static void Add(NSMutableArray *rows,NSString *name,NSArray *frames)
{ [rows addObject:@{@"name":name,@"frames":frames}]; }
int main(void)
{
    @autoreleasepool
    {
        NSMutableArray *rows=[NSMutableArray new];
        for(NSString *mode in @[@"snapshot",@"combined",@"screenshot"])
        {
            for(NSString *kind in @[@"throw",@"nil",@"empty",@"static",@"outside"])
            {
                Reset();snapshotMode=kind;
                Add(rows,[NSString stringWithFormat:@"%@_%@",mode,kind],@[Capture(Screen(),mode)]);
            }
            Reset();screenshotThrows=YES;
            Add(rows,[mode stringByAppendingString:@"_screenshot_throw"],@[Capture(Screen(),mode)]);
        }
        for(NSString *kind in @[@"nil",@"empty",@"unparsable",@"valid",@"parse_throw"])
        {
            Reset();
            if([kind isEqual:@"empty"]) stubTree=@[];
            if([kind isEqual:@"unparsable"]) stubTree=@[@{}];
            if([kind isEqual:@"valid"]) stubTree=ValidStubTree();
            if([kind isEqual:@"parse_throw"])
                stubTree=@[@{@"elem_info":@{@"type":@"Button",@"visible":NSNull.null},@"children":@[]}];
            Add(rows,[@"stub_" stringByAppendingString:kind],@[Capture(Screen(),@"stub")]);
        }
        // A malformed noninteractive parent hides protected descendants, while
        // a normal sibling remains parseable. No new production API is needed
        // to compile these inputs against the frozen pre-fix implementation.
        for(NSString *reason in @[@"visibility",@"geometry",@"hit_test",@"children",@"elem_info",@"node_object",@"rect"])
        {
            Reset();
            NSMutableDictionary *parent=[ValidStubTree().firstObject mutableCopy];
            NSMutableDictionary *info=[parent[@"elem_info"] mutableCopy];
            info[@"type"]=@"Other";info[@"clickable"]=@NO;
            parent[@"children"]=@[@{@"elem_info":@{@"type":@"StaticText",@"label":@"Subscribe premium $9.99 per month",@"visible":@YES},@"children":@[]}];
            if([reason isEqual:@"visibility"]) info[@"visibility"]=@{};
            if([reason isEqual:@"geometry"]) info[@"geometry"]=@{};
            if([reason isEqual:@"hit_test"]) info[@"hit_test"]=@{};
            if([reason isEqual:@"rect"]) { info[@"geometry"]=@{};info[@"rect"]=NSNull.null; }
            parent[@"elem_info"]=info;
            if([reason isEqual:@"children"]) parent[@"children"]=@42;
            if([reason isEqual:@"elem_info"]) parent[@"elem_info"]=NSNull.null;
            id bad=[reason isEqual:@"node_object"] ? (id)@42 : parent;
            stubTree=@[bad,ValidStubTree().firstObject];
            PGStepScreen *same=Screen();NSMutableArray *sequence=[NSMutableArray new];
            [sequence addObject:Capture(same,@"stub")];
            stubTree=ValidStubTree();[sequence addObject:Capture(same,@"stub")];
            Add(rows,[@"integrity_" stringByAppendingString:reason],sequence);
        }
        Reset();stubTree=@[@{@"elem_info":@{@"visibility":@{}}}];
        Add(rows,@"integrity_all_invalid",@[Capture(Screen(),@"stub")]);
        Reset();PGStepScreen *screen=Screen();NSMutableArray *frames=[NSMutableArray new];
        for(int i=0;i<6;i++) [frames addObject:Capture(screen,@"combined")];
        Add(rows,@"cache_budget",frames);
        Reset();screen=Screen();frames=[NSMutableArray new];
        [frames addObject:Capture(screen,@"combined")];[frames addObject:Capture(screen,@"combined")];
        [screen discardTreeCache];[frames addObject:Capture(screen,@"combined")];
        Add(rows,@"cache_discard",frames);
        Reset();screen=Screen();frames=[NSMutableArray new];
        [frames addObject:Capture(screen,@"combined")];
        // Whitebox fault injection of diagnostic provenance only. Production
        // capture/cache logic and the cached pixels remain untouched.
        [screen setValue:nil forKey:@"traceCacheObservationID"];
        [frames addObject:Capture(screen,@"combined")];
        Add(rows,@"cache_unknown_origin",frames);
        for(NSString *kind in @[@"throw",@"nil",@"empty"])
        {
            Reset();screen=Screen();frames=[NSMutableArray new];
            [frames addObject:Capture(screen,@"combined")];snapshotMode=kind;
            [frames addObject:Capture(screen,@"combined")];snapshotMode=@"static";
            [frames addObject:Capture(screen,@"combined")];
            Add(rows,[@"cache_then_" stringByAppendingString:kind],frames);
        }
        Reset();screen=Screen();frames=[NSMutableArray new];
        [frames addObject:Capture(screen,@"screenshot")];[frames addObject:Capture(screen,@"screenshot")];
        Add(rows,@"screenshot_fresh",frames);
        if(NSClassFromString(@"PGSnapshotStructure")!=Nil)
        {
            Reset();structureReported=structureTracing=YES;screen=Screen();
            Add(rows,@"structure_same_pixels_fresh",@[Capture(screen,@"combined"),Capture(screen,@"combined")]);
            Reset();structureReported=structureTracing=YES;screen=Screen();frames=[NSMutableArray arrayWithObject:Capture(screen,@"combined")];
            stubTree=ValidStubTree();[frames addObject:Capture(screen,@"stub")];Add(rows,@"structure_public_then_stub",frames);
            Reset();structureReported=structureTracing=YES;screen=Screen();frames=[NSMutableArray arrayWithObject:Capture(screen,@"combined")];
            structureReported=NO;[frames addObject:Capture(screen,@"combined")];Add(rows,@"structure_public_then_unreported",frames);
            Reset();structureReported=structureTracing=YES;screen=Screen();frames=[NSMutableArray arrayWithObject:Capture(screen,@"combined")];
            snapshotMode=@"throw";[frames addObject:Capture(screen,@"combined")];Add(rows,@"structure_failed_after_complete",frames);
            Reset();structureReported=structureTracing=YES;snapshotMode=@"outside";
            Add(rows,@"structure_outside_keeps_raw_context",@[Capture(Screen(),@"combined")]);
            Reset();structureReported=YES;screen=Screen();frames=[NSMutableArray arrayWithObject:Capture(screen,@"combined")];
            structureTracing=YES;[frames addObject:Capture(screen,@"combined")];
            structureTracing=NO;[frames addObject:Capture(screen,@"combined")];
            Add(rows,@"structure_trace_off_on_off",frames);
        }
        NSData *data=[NSJSONSerialization dataWithJSONObject:rows options:0 error:nil];
        if(!data) return 2;
        puts([[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding].UTF8String);
    }
    return 0;
}
