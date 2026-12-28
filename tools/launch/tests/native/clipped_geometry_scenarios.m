#import "clipped_geometry_scenarios.h"
#import "PGOperatePlayer.h"
#import "PGTargetBinding.h"
#import "PGActionFilter.h"
#import "PGActionTiming.h"
#import "PGObservationTrace.h"
#import "PGStepScreen.h"
#import <CoreFoundation/CoreFoundation.h>
#include <float.h>
#include <math.h>

// No dependency on a new geometry header, initializer or implementation. All
// geometry enters through production JSON parsing or the production trace codec.
// Only the getter is declared dynamically so old headers remain compilable.
@protocol PGClippedNodeAPI <NSObject>
@property (nonatomic, readonly, nullable) id geometry;
@end
@protocol PGClippedReceiptAPI <NSObject>
@property (nonatomic, copy, readonly) NSString *executionID;
@property (nonatomic, readonly) BOOL injectionAttempted;
@property (nonatomic, readonly) XCUIApplicationState finalState;
@property (nonatomic, readonly) NSTimeInterval finishedAt;
@end
@protocol PGClippedPlayerAPI <NSObject>
+ (PGOperateResult)traceOperate:(PGOperate *)operate nodes:(NSArray *)nodes
    inApp:(XCUIApplication *)application cases:(PGCaseSchedule *)cases log:(PGEventLog *)log
    timeoutMillis:(NSInteger)timeoutMillis resolveElement:(BOOL)resolveElement
    screen:(CGSize)screen policy:(PGExecutionPolicy *)policy receipt:(id __autoreleasing *)receipt;
@end

@interface PGClippedClockPlayer : PGOperatePlayer
@end
@implementation PGClippedClockPlayer
+ (PGActionTiming *)actionTiming
{
    return [[PGActionTiming alloc] initWithClock:^NSTimeInterval { return PGTestUptime; }];
}
@end

static void Check(BOOL passed, NSString *reason)
{
    if(!passed) @throw [NSException exceptionWithName:@"ClippedGeometryScenario" reason:reason userInfo:nil];
}
static NSArray *PGGeometryRectValues(PGElementRect r) { return @[@(r.left), @(r.top), @(r.width), @(r.height)]; }
static NSArray *Frame(CGRect r) { return @[@(r.origin.x), @(r.origin.y), @(r.size.width), @(r.size.height)]; }
static BOOL Near(double a, double b) { return fabs(a - b) < 0.000001; }
static BOOL SameFrame(CGRect a, CGRect b)
{
    return Near(a.origin.x, b.origin.x) && Near(a.origin.y, b.origin.y) &&
        Near(a.size.width, b.size.width) && Near(a.size.height, b.size.height);
}
static NSDictionary *Geometry(NSArray *frame, id clip) { return @{@"frame": frame, @"clip": clip}; }
static NSDictionary *Item(NSString *identifier, NSString *label, NSArray *rect, id geometry)
{
    NSMutableDictionary *info = [@{@"type": @"Button", @"identifier": identifier, @"label": label,
        @"value": @"", @"controller": @"Geometry.Page", @"visible": @YES, @"interactive": @YES,
        @"clickable": @YES, @"scrollable": @NO, @"sheet": @NO, @"enabled": @YES,
        @"rect": @{@"left": rect[0], @"top": rect[1], @"width": rect[2], @"height": rect[3]}} mutableCopy];
    if(geometry != nil) info[@"geometry"] = geometry;
    return @{@"elem_info": info, @"children": @[]};
}
static PGElementNode *Node(NSArray *rect, id geometry)
{
    NSArray<PGElementNode *> *nodes = [PGElementNode nodesFromResult:@[Item(@"primary", @"Open details", rect, geometry)]];
    Check(nodes.count == 1, @"valid source JSON must produce one production node");
    return nodes.firstObject;
}
static void HasGeometry(PGElementNode *node, BOOL expected)
{
    BOOL getter = [node respondsToSelector:@selector(geometry)];
    id geometry = getter ? [(id<PGClippedNodeAPI>)node geometry] : nil;
    if(expected)
    {
        Class cls = NSClassFromString(@"PGElementGeometry");
        Check(getter && cls != Nil && [geometry isKindOfClass:cls],
            @"declared geometry must be retained as a real production PGElementGeometry; old baseline must fail, not skip");
    }
    else Check(geometry == nil, @"unknown geometry must stay nil, including visible legacy nodes");
}
static XCUIApplication *Application(void)
{
    XCUIApplication *app = [XCUIApplication new]; app.state = XCUIApplicationStateRunningForeground;
    app.frame = CGRectMake(0, 0, 390, 844);
    XCUIElement *keyboard = [XCUIElement new]; keyboard.exists = YES;
    app.keyboards = [XCUIElementQuery new]; app.keyboards.allElementsBoundByIndex = @[keyboard];
    return app;
}
static XCUIElement *Live(PGElementNode *source, CGRect frame)
{
    XCUIElement *live = [XCUIElement new]; live.elementType = XCUIElementTypeButton;
    live.identifier = source.identifier; live.label = source.label; live.frame = frame;
    live.exists = YES; live.enabled = YES;
    return live;
}
static NSArray *Records(NSString *path)
{
    NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
    Check(text != nil, @"production event log must be readable");
    NSMutableArray *records = [NSMutableArray array];
    for(NSString *line in [text componentsSeparatedByString:@"\n"])
    {
        if(!line.length) continue;
        id value = [NSJSONSerialization JSONObjectWithData:[line dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL];
        Check([value isKindOfClass:NSDictionary.class], @"production event record must be JSON");
        [records addObject:value];
    }
    return records;
}
static NSDictionary *Event(NSDictionary *run, NSString *type)
{
    for(NSDictionary *event in run[@"events"]) if([event[@"event_type"] isEqual:type]) return event;
    return @{};
}
static NSUInteger EventCount(NSDictionary *run, NSString *type)
{
    NSUInteger count = 0;
    for(NSDictionary *event in run[@"events"]) if([event[@"event_type"] isEqual:type]) count++;
    return count;
}
static NSDictionary *Execute(PGOperate *operate, NSArray<PGElementNode *> *nodes, PGExecutionPolicy *policy, NSMutableDictionary *evidence)
{
    NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    PGEventLog *log = [[PGEventLog alloc] initWithDirectory:directory];
    PGCaseSchedule *cases = [[PGCaseSchedule alloc] initWithCases:@[@{@"timeout": @120}]];
    id receipt = [NSObject new];
    BOOL supported = [PGClippedClockPlayer respondsToSelector:@selector(traceOperate:nodes:inApp:cases:log:timeoutMillis:resolveElement:screen:policy:receipt:)];
    NSTimeInterval before = NSProcessInfo.processInfo.systemUptime;
    PGOperateResult result;
    @try
    {
        if(supported)
            result = [(Class<PGClippedPlayerAPI>)PGClippedClockPlayer.class traceOperate:operate nodes:nodes
                inApp:Application() cases:cases log:log timeoutMillis:8000 resolveElement:YES
                screen:CGSizeMake(390, 844) policy:policy receipt:&receipt];
        else
        {
            receipt = nil;
            result = [PGClippedClockPlayer traceOperate:operate nodes:nodes inApp:Application() cases:cases log:log
                timeoutMillis:8000 resolveElement:YES screen:CGSizeMake(390, 844) policy:policy];
        }
        NSTimeInterval after = NSProcessInfo.processInfo.systemUptime;
        [log finish];
        NSDictionary *run = @{@"result": @(result), @"failures": @(cases.failCount), @"events": Records(log.filePath),
            @"points": [PGTestInjectionPoints copy], @"taps": @(PGTestTapCount), @"texts": @(PGTestTextCount),
            @"queries": @(PGTestQueryCount), @"snapshots": @(PGTestElementSnapshotCount),
            @"hittable_reads": @(PGTestHittableReadCount), @"receipt_supported": @(supported),
            @"receipt": receipt ?: NSNull.null, @"before": @(before), @"after": @(after)};
        // Preserve only JSON facts in exported scenario evidence.
        NSMutableDictionary *facts = [run mutableCopy]; [facts removeObjectForKey:@"receipt"];
        Class receiptClass = NSClassFromString(@"PGExecutionReceipt");
        BOOL validReceipt = receiptClass != Nil && [receipt isKindOfClass:receiptClass];
        facts[@"receipt_present"] = @(validReceipt);
        if(validReceipt)
        {
            id<PGClippedReceiptAPI> value = receipt;
            facts[@"receipt"] = @{@"execution_id": value.executionID ?: @"", @"injection_attempted": @(value.injectionAttempted),
                @"final_state": @(value.finalState), @"finished_at": @(value.finishedAt)};
        }
        evidence[@"execution"] = facts;
        return run;
    }
    @finally { [log finish]; [[NSFileManager defaultManager] removeItemAtPath:directory error:NULL]; }
}
static NSDictionary *Click(PGElementNode *node, NSArray<PGElementNode *> *nodes, NSMutableDictionary *evidence)
{
    evidence[@"source_rect"] = PGGeometryRectValues(node.rect);
    return Execute([PGOperate clickOnNode:node], nodes, [[PGExecutionPolicy alloc] initWithAllowsRestart:NO], evidence);
}
static void Receipt(NSDictionary *run, BOOL attempted)
{
    id<PGClippedReceiptAPI> receipt = run[@"receipt"];
    Class cls = NSClassFromString(@"PGExecutionReceipt");
    Check(cls != Nil && [(id)receipt isKindOfClass:cls], @"every player result must replace the receipt outparam with production facts");
    Check(receipt.executionID.length > 0 && receipt.injectionAttempted == attempted &&
        receipt.finalState == XCUIApplicationStateRunningForeground && isfinite(receipt.finishedAt) &&
        receipt.finishedAt >= [run[@"before"] doubleValue] && receipt.finishedAt <= [run[@"after"] doubleValue],
        @"receipt must record actual injection ownership, foreground state and real completion uptime");
    NSDictionary *start = Event(run, @"action_start"), *end = Event(run, @"action_end");
    Check(EventCount(run, @"action_start") == 1 && EventCount(run, @"action_end") == 1 &&
        [start[@"execution_id"] isEqual:receipt.executionID] && [end[@"execution_id"] isEqual:receipt.executionID],
        @"one execution must have exactly one linked start/end pair");
    id flag = end[@"injection_attempted"];
    Check([flag isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)flag) == CFBooleanGetTypeID() &&
        [flag boolValue] == attempted, @"action_end injection fact must agree with the receipt and be a JSON boolean");
    Check([run[@"hittable_reads"] integerValue] == 0, @"geometry binding must never read isHittable");
}
static void Accept(NSDictionary *run, CGPoint expected, CGRect clip)
{
    Check([run[@"result"] integerValue] == PGOperateResultSuccess && [run[@"failures"] integerValue] == 0 &&
        [run[@"taps"] integerValue] == 1 && [run[@"texts"] integerValue] == 0 && [run[@"points"] count] == 1,
        @"a verified clipped target must inject exactly once, without text, retries or failure accounting");
    NSArray *point = [run[@"points"] firstObject];
    Check(point.count == 2 && Near([point[0] doubleValue], expected.x) && Near([point[1] doubleValue], expected.y),
        @"actual transport point must equal the fresh clipped center, preserving double precision");
    Check(CGRectContainsPoint(clip, CGPointMake([point[0] doubleValue], [point[1] doubleValue])), @"actual tap must lie inside the declared clip");
    Check([run[@"queries"] integerValue] == 1 && [run[@"snapshots"] integerValue] == 2 &&
        EventCount(run, @"target_binding") == 1 && [Event(run, @"target_binding")[@"result"] isEqual:@"verified"],
        @"one named candidate must receive initial and final snapshots from the real binding");
    Receipt(run, YES);
}
static void Reject(NSDictionary *run, PGOperateResult expected)
{
    Check([run[@"result"] integerValue] == expected && [run[@"taps"] integerValue] == 0 &&
        [run[@"texts"] integerValue] == 0 && [run[@"points"] count] == 0,
        @"denial must reach the expected player result without a stale-coordinate fallback or any injection");
    Check([run[@"failures"] integerValue] == (expected == PGOperateResultSkipped ? 0 : 1), @"denial must preserve normal failure accounting");
    Receipt(run, NO);
}
static PGStepScreen *Screen(NSArray<PGElementNode *> *nodes)
{
    PGStepScreen *screen = [PGStepScreen new]; screen.nodes = nodes; screen.pixelNodes = @[];
    screen.observationID = @"geometry-observation"; screen.captureStartedAt = 100;
    screen.source = @"stub"; screen.activity = @"Geometry.Page";
    screen.screenSize = CGSizeMake(390, 844); screen.pixelSize = screen.screenSize;
    screen.usePoints = YES; screen.hierarchyInspected = YES; screen.fingerprint = 17;
    return screen;
}
// A fixed legacy wire fixture makes v1/v2/v3 decode tests independent of whether
// the encoder under test has implemented geometry. This is data, not a codec.
static NSMutableDictionary *WireNode(NSInteger version)
{
    NSMutableDictionary *node = [@{@"type": @"Button", @"identifier": @"primary", @"label": @"Open details",
        @"value": @"", @"controller": @"Geometry.Page", @"path": @"0",
        @"rect": @[@40, @100, @40, @100], @"visible": @YES, @"interactive": @YES,
        @"clickable": @YES, @"scrollable": @NO, @"sheet": @NO, @"children": @[]} mutableCopy];
    if(version >= 2) { node[@"nodeVersion"] = @(version); node[@"enabled"] = NSNull.null; }
    if(version >= 3) node[@"geometry"] = Geometry(@[@40.0, @100.0, @200.0, @100.0], @[@0.0, @0.0, @80.0, @844.0]);
    return node;
}
static NSMutableDictionary *WireFrame(NSDictionary *node)
{
    return [@{@"complete": @YES, @"observationID": @"wire-geometry", @"captureStartedAt": @100.0,
        @"source": @"stub", @"screenSize": @[@390, @844], @"pixelSize": @[@390, @844],
        @"nodes": @[node], @"pixelNodes": @[], @"activity": @"Geometry.Page", @"fingerprint": @"0000000000000011",
        @"outside": @NO, @"hierarchyInspected": @YES, @"hierarchyUnread": @NO, @"usePoints": @YES,
        @"correctionDone": @NO} mutableCopy];
}
static void RejectWire(NSDictionary *frame, NSString *name, NSMutableArray *observed)
{
    NSError *error = nil;
    PGStepScreen *decoded = [PGObservationTrace screenFromFrame:frame error:&error];
    [observed addObject:@{@"mutation": name, @"rejected": @(decoded == nil), @"error": error.localizedDescription ?: @""}];
    Check(decoded == nil && error != nil, [@"strict codec accepted invalid geometry: " stringByAppendingString:name]);
}

NSArray<NSDictionary *> *PGClippedGeometryScenarios(void)
{
    NSMutableArray *results = [NSMutableArray array];
    void (^scenario)(NSString *, void (^)(NSMutableDictionary *)) = ^(NSString *name, void (^body)(NSMutableDictionary *)) {
        PGResetTestTransport(); NSMutableDictionary *evidence = [NSMutableDictionary dictionary];
        @try { body(evidence); [results addObject:@{@"name": [@"clipped_geometry_" stringByAppendingString:name], @"passed": @YES, @"observed": evidence}]; }
        @catch(NSException *exception) { [results addObject:@{@"name": [@"clipped_geometry_" stringByAppendingString:name], @"passed": @NO,
            @"reason": exception.reason ?: exception.name, @"observed": evidence}]; }
    };
    // These expected rectangles/points are literal outcomes, not a copy of the
    // production intersection or IoU algorithm. In all four the old full-frame
    // center (140,150) lies outside the declared clip.
    NSArray *sides = @[
        @{@"name": @"left", @"clip": @[@200, @0, @190, @844], @"rect": @[@200, @100, @40, @100], @"point": @[@220, @150]},
        @{@"name": @"right", @"clip": @[@0, @0, @80, @844], @"rect": @[@40, @100, @40, @100], @"point": @[@60, @150]},
        @{@"name": @"top", @"clip": @[@0, @180, @390, @664], @"rect": @[@40, @180, @200, @20], @"point": @[@140, @190]},
        @{@"name": @"bottom", @"clip": @[@0, @0, @390, @120], @"rect": @[@40, @100, @200, @20], @"point": @[@140, @110]}];
    for(NSDictionary *side in sides)
        scenario([@"single_tap_" stringByAppendingString:side[@"name"]], ^(NSMutableDictionary *evidence) {
            NSArray *tuple = side[@"clip"], *point = side[@"point"];
            CGRect clip = CGRectMake([tuple[0] doubleValue], [tuple[1] doubleValue], [tuple[2] doubleValue], [tuple[3] doubleValue]);
            evidence[@"geometry"] = Geometry(@[@40, @100, @200, @100], tuple);
            PGElementNode *node = Node(side[@"rect"], evidence[@"geometry"]);
            Check(!CGRectContainsPoint(clip, CGPointMake(140, 150)), @"fixture must put original frame center outside clip");
            Check([PGActionFilter includeNode:node kind:PGActionFilterEnabled visits:0], @"ordinary clipped control must remain selectable");
            PGTestElements = @[Live(node, CGRectMake(40, 100, 200, 100))];
            Accept(Click(node, @[node], evidence), CGPointMake([point[0] doubleValue], [point[1] doubleValue]), clip);
            HasGeometry(node, YES);
        });
    scenario(@"fresh_shift_uses_fractional_clipped_center", ^(NSMutableDictionary *evidence) {
        NSDictionary *geometry = Geometry(@[@40.25, @100.75, @200.5, @100.5], @[@0.0, @0.0, @100.75, @844.0]);
        PGElementNode *node = Node(@[@40, @101, @61, @101], geometry);
        CGRect fresh = CGRectMake(48.25, 104.75, 200.5, 100.5); PGTestElements = @[Live(node, fresh)];
        evidence[@"geometry"] = geometry; evidence[@"fresh_frame"] = Frame(fresh);
        Accept(Click(node, @[node], evidence), CGPointMake(74.5, 155), CGRectMake(0, 0, 100.75, 844));
        Check([PGGeometryRectValues(node.rect) isEqual:@[@40, @101, @61, @101]], @"source rect must match the real Stub's component-wise round; action center retains the exact fresh intersection");
        PGElementNode *negative = Node(@[@-21, @-6, @80, @90],
            Geometry(@[@-40.75, @-10.25, @100.5, @100.5], @[@-20.5, @-5.75, @80.25, @90.0]));
        evidence[@"negative_intersection_rect"] = PGGeometryRectValues(negative.rect);
        Check([PGGeometryRectValues(negative.rect) isEqual:@[@-21, @-6, @80, @90]], @"source rect must round negative half points away from zero like the real Stub");
    });
    scenario(@"full_frame_iou_point_seven_boundary_unchanged", ^(NSMutableDictionary *evidence) {
        NSMutableArray *observed = [NSMutableArray array]; evidence[@"cases"] = observed;
        for(NSNumber *delta in @[@12, @13])
        {
            PGResetTestTransport();
            PGElementNode *node = Node(@[@40, @100, @40, @68], Geometry(@[@40, @100, @120, @68], @[@0, @0, @80, @844]));
            PGTestElements = @[Live(node, CGRectMake(40, 100 + delta.integerValue, 120, 68))];
            NSMutableDictionary *one = [@{@"delta_y": delta} mutableCopy]; [observed addObject:one];
            NSDictionary *run = Click(node, @[node], one);
            // For dy=12: 120*56 / (120*80) == 0.7 exactly.
            if(delta.integerValue == 12) Accept(run, CGPointMake(60, 146), CGRectMake(0, 0, 80, 844));
            else
            {
                Reject(run, PGOperateResultTargetNotFound);
                Check([Event(run, @"target_binding")[@"reason"] isEqual:@"geometry_changed"], @"IoU threshold must continue to reject real source-frame movement");
            }
        }
    });
    scenario(@"moved_full_frame_rejected_even_when_clip_unchanged", ^(NSMutableDictionary *evidence) {
        PGElementNode *node = Node(@[@100, @100, @40, @100], Geometry(@[@40, @100, @200, @100], @[@100, @100, @40, @100]));
        // Both source/fresh intersections equal (100,100,40,100), but full
        // frames moved 60 points: retaining the clipped center cannot authorize it.
        PGTestElements = @[Live(node, CGRectMake(100, 100, 200, 100))];
        NSDictionary *run = Click(node, @[node], evidence); Reject(run, PGOperateResultTargetNotFound);
        Check([Event(run, @"target_binding")[@"reason"] isEqual:@"geometry_changed"], @"binding must compare full source/fresh frames before clipping");
    });
    scenario(@"legacy_geometry_keeps_original_frame_consistency", ^(NSMutableDictionary *evidence) {
        PGElementNode *node = Node(@[@40, @100, @40, @100], nil); HasGeometry(node, NO);
        PGTestElements = @[Live(node, CGRectMake(40, 100, 200, 100))];
        NSMutableDictionary *unknown = [NSMutableDictionary dictionary]; evidence[@"unknown_full_frame"] = unknown;
        Reject(Click(node, @[node], unknown), PGOperateResultTargetNotFound);
        PGResetTestTransport();
        node = Node(@[@40, @100, @200, @100], nil); HasGeometry(node, NO);
        PGTestElements = @[Live(node, CGRectMake(48, 104, 200, 100))];
        Accept(Click(node, @[node], evidence), CGPointMake(148, 154), CGRectMake(0, 0, 390, 844));
        NSDictionary *wire = [PGObservationTrace frameForScreen:Screen(@[node])];
        NSDictionary *encoded = [wire[@"nodes"] firstObject]; evidence[@"encoded_node"] = encoded ?: @{};
        Check([encoded[@"nodeVersion"] isEqual:@2] && encoded[@"geometry"] == nil, @"fresh legacy source stays v2 without an invented clip");
    });
    scenario(@"empty_source_intersection_is_zero_and_not_selectable", ^(NSMutableDictionary *evidence) {
        PGElementNode *node = Node(@[@0, @0, @0, @0], Geometry(@[@40, @100, @200, @100], @[@300, @300, @40, @40]));
        evidence[@"rect"] = PGGeometryRectValues(node.rect);
        Check([PGGeometryRectValues(node.rect) isEqual:@[@0, @0, @0, @0]], @"disjoint declared geometry must preserve canonical rectZero");
        Check(![PGActionFilter includeNode:node kind:PGActionFilterValid visits:0] &&
            ![PGActionFilter includeNode:node kind:PGActionFilterEnabled visits:0], @"empty clipped area must not enter candidate selection");
        PGTestElements = @[Live(node, CGRectMake(40, 100, 200, 100))];
        Reject(Click(node, @[node], evidence), PGOperateResultTargetNotFound); HasGeometry(node, YES);
        NSDictionary *frame = [PGObservationTrace frameForScreen:Screen(@[node])];
        PGStepScreen *decoded = [PGObservationTrace screenFromFrame:frame error:NULL];
        Check(decoded != nil && [[PGObservationTrace frameForScreen:decoded] isEqual:frame] &&
            [PGGeometryRectValues(decoded.nodes.firstObject.rect) isEqual:@[@0, @0, @0, @0]], @"empty intersection is valid v3 observation evidence and must round-trip without becoming clickable");
        PGElementNode *touching = Node(@[@0, @0, @0, @0], Geometry(@[@40, @100, @200, @100], @[@240, @100, @40, @100]));
        Check([PGGeometryRectValues(touching.rect) isEqual:@[@0, @0, @0, @0]], @"edge-touching frames must also canonicalize to rectZero");
        PGElementNode *zeroFrame = Node(@[@0, @0, @0, @0], Geometry(@[@40, @100, @0, @100], @[@0, @0, @80, @844]));
        HasGeometry(zeroFrame, YES);
        NSDictionary *zeroWire = [PGObservationTrace frameForScreen:Screen(@[zeroFrame])];
        Check([PGGeometryRectValues(zeroFrame.rect) isEqual:@[@0, @0, @0, @0]] &&
            [PGObservationTrace screenFromFrame:zeroWire error:NULL] != nil, @"zero source-frame extent is valid empty evidence, with a positive clip");
    });
    scenario(@"fresh_intersection_empty_despite_continuous_full_frame", ^(NSMutableDictionary *evidence) {
        NSMutableArray *observed = [NSMutableArray array]; evidence[@"cases"] = observed;
        for(NSNumber *x in @[@52.0, @49.5])
        {
            PGResetTestTransport();
            PGElementNode *node = Node(@[@40, @100, @10, @100], Geometry(@[@40, @100, @200, @100], @[@40, @100, @10, @100]));
            PGTestElements = @[Live(node, CGRectMake(x.doubleValue, 100, 200, 100))];
            NSMutableDictionary *one = [@{@"fresh_x": x, @"remaining_width": x.doubleValue == 49.5 ? @0.5 : @0} mutableCopy];
            [observed addObject:one]; Reject(Click(node, @[node], one), PGOperateResultTargetNotFound);
            Check(PGTestQueryCount == 1 && PGTestElementSnapshotCount == 2, @"empty or subpoint fresh clip must deny after reading the real candidate snapshot");
        }
    });
    scenario(@"subpoint_parent_geometry_preserves_visible_child", ^(NSMutableDictionary *evidence) {
        NSMutableDictionary *parent = [Item(@"container", @"Narrow container", @[@0, @0, @0, @0],
            Geometry(@[@0, @20, @0.5, @50], @[@0, @0, @390, @844])) mutableCopy];
        NSMutableDictionary *info = [parent[@"elem_info"] mutableCopy];
        info[@"type"] = @"UIView"; info[@"visible"] = @NO; info[@"interactive"] = @NO; info[@"clickable"] = @NO;
        parent[@"elem_info"] = info;
        parent[@"children"] = @[Item(@"primary", @"Open details", @[@40, @100, @120, @44],
            Geometry(@[@40, @100, @120, @44], @[@0, @0, @390, @844]))];
        NSArray<PGElementNode *> *nodes = [PGElementNode nodesFromResult:@[parent]];
        PGElementNode *container = nodes.firstObject, *child = container.children.firstObject;
        evidence[@"roots"] = @(nodes.count); evidence[@"children"] = @(container.children.count);
        Check(nodes.count == 1 && container.children.count == 1 && [PGGeometryRectValues(container.rect) isEqual:@[@0, @0, @0, @0]] &&
            !container.visible && child.visible && [PGGeometryRectValues(child.rect) isEqual:@[@40, @100, @120, @44]],
            @"valid subpoint parent geometry must retain its child and must not propagate parent invisibility or rectZero to that child");
        Check([PGActionFilter includeNode:child kind:PGActionFilterEnabled visits:0], @"non-clipping subpoint parent must not suppress a visible child");
        PGTestElements = @[Live(child, CGRectMake(40, 100, 120, 44))];
        Accept(Click(child, nodes, evidence), CGPointMake(100, 122), CGRectMake(0, 0, 390, 844));
        HasGeometry(container, YES); HasGeometry(child, YES);
        NSDictionary *frame = [PGObservationTrace frameForScreen:Screen(nodes)];
        PGStepScreen *decoded = [PGObservationTrace screenFromFrame:frame error:NULL];
        Check(decoded != nil && [[PGObservationTrace frameForScreen:decoded] isEqual:frame] &&
            decoded.nodes.firstObject.children.firstObject.visible, @"trace v3 must retain the valid subpoint-parent/visible-child observation losslessly");
    });
    scenario(@"malformed_declared_geometry_drops_entire_subtree", ^(NSMutableDictionary *evidence) {
        NSArray *bad = @[NSNull.null, @YES, @"geometry", @[], @{}, @{@"frame": @[@40, @100, @200, @100]},
            @{@"clip": @[@0, @0, @80, @844]}, Geometry(@[@40, @100, @200], @[@0, @0, @80, @844]),
            Geometry(@[@40, @100, @200, @100], @[@0, @0, @80, @844, @0])];
        NSMutableArray *observed = [NSMutableArray array]; evidence[@"cases"] = observed;
        for(NSUInteger i = 0; i < bad.count; i++)
        {
            NSMutableDictionary *parent = [Item(@"primary", @"Open details", @[@40, @100, @40, @100], bad[i]) mutableCopy];
            parent[@"children"] = @[Item(@"child", @"Child", @[@40, @100, @40, @40], nil)];
            NSArray<PGElementNode *> *nodes = [PGElementNode nodesFromResult:@[parent, Item(@"sibling", @"Sibling", @[@250, @400, @80, @40], nil)]];
            NSArray *flat = [PGElementNode flattenedNodes:nodes];
            [observed addObject:@{@"case": @(i), @"roots": @(nodes.count), @"flattened": @(flat.count)}];
            Check(nodes.count == 1 && flat.count == 1 && [[nodes.firstObject identifier] isEqual:@"sibling"],
                @"malformed declared geometry must discard its node and descendants, preserving independent siblings");
        }
    });
    scenario(@"strict_geometry_numbers_no_bool_string_nan_or_infinity", ^(NSMutableDictionary *evidence) {
        NSMutableArray *observed = [NSMutableArray array]; evidence[@"cases"] = observed;
        // Non-finite values cannot be JSON-serialized; pass Foundation input
        // directly to the production parser and export only the mutation label.
        NSArray *invalid = @[@YES, @NO, @"40", NSNull.null, @(NAN), @(INFINITY), @(-INFINITY), @((double)NSIntegerMax / 8.0)];
        for(NSString *key in @[@"frame", @"clip"])
            for(NSUInteger component = 0; component < 4; component++)
                for(NSUInteger i = 0; i < invalid.count; i++)
                {
                    NSMutableDictionary *geometry = [Geometry(@[@40, @100, @200, @100], @[@0, @0, @80, @844]) mutableCopy];
                    NSMutableArray *tuple = [geometry[key] mutableCopy]; tuple[component] = invalid[i]; geometry[key] = tuple;
                    NSArray<PGElementNode *> *nodes = [PGElementNode nodesFromResult:@[Item(@"primary", @"Open details", @[@40, @100, @40, @100], geometry)]];
                    [observed addObject:@{@"field": key, @"component": @(component), @"invalid_case": @(i), @"nodes": @(nodes.count)}];
                    Check(nodes.count == 0, @"declared geometry requires finite non-boolean numbers with abs <= NSIntegerMax/16");
                }
        for(NSDictionary *geometry in @[
            Geometry(@[@40, @100, @-1, @100], @[@0, @0, @80, @844]),
            Geometry(@[@40, @100, @200, @-1], @[@0, @0, @80, @844]),
            Geometry(@[@40, @100, @200, @100], @[@0, @0, @0, @844]),
            Geometry(@[@40, @100, @200, @100], @[@0, @0, @-80, @844]),
            Geometry(@[@(DBL_MAX), @100, @(DBL_MAX), @100], @[@0, @0, @80, @844])])
            Check([PGElementNode nodesFromResult:@[Item(@"primary", @"Open details", @[@40, @100, @40, @100], geometry)]].count == 0,
                @"invalid extents and overflowing frame bounds must not be accepted");
    });
    scenario(@"declared_rect_mismatch_or_partial_rect_drops_node", ^(NSMutableDictionary *evidence) {
        NSDictionary *geometry = Geometry(@[@40.25, @100.75, @200.5, @100.5], @[@0, @0, @100.75, @844]);
        NSMutableArray *observed = [NSMutableArray array]; evidence[@"cases"] = observed;
        NSArray *badRects = @[@{@"left": @40, @"top": @101, @"width": @62, @"height": @101},
            @{@"left": @40, @"top": @102, @"width": @61, @"height": @101},
            @{@"left": @40, @"top": @101, @"width": @61}, NSNull.null];
        for(id rect in badRects)
        {
            NSMutableDictionary *item = [Item(@"primary", @"Open details", @[@40, @101, @61, @101], geometry) mutableCopy];
            NSMutableDictionary *info = [item[@"elem_info"] mutableCopy]; info[@"rect"] = rect; item[@"elem_info"] = info;
            NSArray<PGElementNode *> *nodes = [PGElementNode nodesFromResult:@[item]];
            [observed addObject:@{@"nodes": @(nodes.count)}]; Check(nodes.count == 0, @"declared rect must agree with each producer-rounded intersection component");
        }
    });
    scenario(@"legacy_json_keeps_lenient_rect_and_missing_geometry", ^(NSMutableDictionary *evidence) {
        NSMutableDictionary *item = [Item(@"primary", @"Open details", @[@40, @100, @200, @100], nil) mutableCopy];
        NSMutableDictionary *info = [item[@"elem_info"] mutableCopy];
        info[@"rect"] = @{@"left": @"40", @"top": @100.75, @"width": @200, @"height": @100};
        [info removeObjectForKey:@"enabled"]; item[@"elem_info"] = info;
        NSArray<PGElementNode *> *nodes = [PGElementNode nodesFromResult:@[item]]; PGElementNode *node = nodes.firstObject;
        Check(nodes.count == 1 && [PGGeometryRectValues(node.rect) isEqual:@[@40, @100, @200, @100]] && node.enabled == nil,
            @"absence of geometry must preserve the legacy parser, including unknown enabled evidence");
        HasGeometry(node, NO); evidence[@"rect"] = PGGeometryRectValues(node.rect);
        [info removeObjectForKey:@"rect"];
        node = [[PGElementNode nodesFromResult:@[@{@"elem_info": info}]] firstObject];
        Check(node != nil && [PGGeometryRectValues(node.rect) isEqual:@[@0, @0, @0, @0]], @"legacy missing rect still produces a rectZero node");
    });
    scenario(@"v3_encoder_preserves_double_geometry_and_legacy_child", ^(NSMutableDictionary *evidence) {
        NSDictionary *geometry = Geometry(@[@40.25, @100.75, @200.5, @100.5], @[@0, @0, @100.75, @844]);
        PGElementNode *node = Node(@[@40, @101, @61, @101], geometry);
        PGElementNode *child = Node(@[@45, @110, @20, @20], nil); child.identifier = @"child"; node.children = @[child];
        NSDictionary *frame = [PGObservationTrace frameForScreen:Screen(@[node])]; evidence[@"frame"] = frame;
        Check([frame[@"complete"] boolValue], @"production encoder must accept valid declared geometry");
        NSDictionary *wire = [frame[@"nodes"] firstObject], *childWire = [wire[@"children"] firstObject];
        Check([wire[@"nodeVersion"] isEqual:@3] && [wire[@"geometry"] isEqual:geometry] &&
            [wire[@"rect"] isEqual:@[@40, @101, @61, @101]], @"geometry node must encode as v3 with unrounded frame/clip and producer-rounded rect");
        Check([childWire[@"nodeVersion"] isEqual:@2] && childWire[@"geometry"] == nil, @"parent geometry must not be inherited or fabricated on a legacy child");
        NSError *error = nil; PGStepScreen *decoded = [PGObservationTrace screenFromFrame:frame error:&error];
        Check(decoded != nil && error == nil && [[PGObservationTrace frameForScreen:decoded] isEqual:frame], @"mixed v3/v2 tree must round-trip losslessly");
        HasGeometry(decoded.nodes.firstObject, YES); HasGeometry([decoded.nodes.firstObject children].firstObject, NO);
    });
    scenario(@"v3_wire_decode_binding_and_player_use_retained_clip", ^(NSMutableDictionary *evidence) {
        NSDictionary *frame = WireFrame(WireNode(3)); NSError *error = nil;
        PGStepScreen *decoded = [PGObservationTrace screenFromFrame:frame error:&error];
        evidence[@"decode_error"] = error.localizedDescription ?: @"";
        Check(decoded != nil && error == nil, @"a valid hand-authored v3 wire node must decode even against the same old-baseline scenario source");
        PGElementNode *node = decoded.nodes.firstObject; HasGeometry(node, YES);
        PGTestElements = @[Live(node, CGRectMake(48, 104, 200, 100))];
        PGTargetBinding *binding = [PGTargetBinding bindNode:node inApplication:Application()];
        evidence[@"binding"] = @{@"reason": binding.reason, @"frame": Frame(binding.frame)};
        Check(binding.element != nil && SameFrame(binding.frame, CGRectMake(48, 104, 32, 100)), @"binding.frame must be freshFrame intersect clip, not full fresh frame");
        Check(PGTestQueryCount == 1 && PGTestElementSnapshotCount == 2 && PGTestTapCount == 0 && PGTestHittableReadCount == 0,
            @"direct binding must recheck the selected candidate and never inject or ask for hittability");
        Check([[PGObservationTrace frameForScreen:decoded] isEqual:frame], @"binding must not mutate the recorded source geometry");
        PGResetTestTransport(); PGTestElements = @[Live(node, CGRectMake(48, 104, 200, 100))];
        Accept(Click(node, decoded.nodes, evidence), CGPointMake(64, 154), CGRectMake(0, 0, 80, 844));
    });
    scenario(@"v3_rejects_missing_partial_or_malformed_geometry", ^(NSMutableDictionary *evidence) {
        NSMutableArray *observed = [NSMutableArray array]; evidence[@"cases"] = observed;
        NSArray *bad = @[NSNull.null, @YES, @[], @{}, @{@"frame": @[@40, @100, @200, @100]},
            Geometry(@[@40, @100, @200], @[@0, @0, @80, @844]), Geometry(@[@40, @100, @200, @100], @"clip")];
        for(NSUInteger i = 0; i <= bad.count; i++)
        {
            NSMutableDictionary *wire = WireNode(3);
            if(i == bad.count) [wire removeObjectForKey:@"geometry"]; else wire[@"geometry"] = bad[i];
            RejectWire(WireFrame(wire), [NSString stringWithFormat:@"geometry_shape_%lu", (unsigned long)i], observed);
        }
    });
    scenario(@"v3_rejects_bool_string_nan_and_infinity_components", ^(NSMutableDictionary *evidence) {
        NSMutableArray *observed = [NSMutableArray array]; evidence[@"cases"] = observed;
        NSArray *invalid = @[@YES, @NO, @"40", NSNull.null, @(NAN), @(INFINITY), @(-INFINITY), @((double)NSIntegerMax / 8.0)];
        for(NSString *key in @[@"frame", @"clip"])
            for(NSUInteger component = 0; component < 4; component++)
                for(NSUInteger i = 0; i < invalid.count; i++)
                {
                    NSMutableDictionary *wire = WireNode(3), *geometry = [wire[@"geometry"] mutableCopy];
                    NSMutableArray *tuple = [geometry[key] mutableCopy]; tuple[component] = invalid[i]; geometry[key] = tuple; wire[@"geometry"] = geometry;
                    RejectWire(WireFrame(wire), [NSString stringWithFormat:@"%@_%lu_invalid_%lu", key, (unsigned long)component, (unsigned long)i], observed);
                }
        NSArray *badExtents = @[
            Geometry(@[@40, @100, @-1, @100], @[@0, @0, @80, @844]),
            Geometry(@[@40, @100, @200, @-1], @[@0, @0, @80, @844]),
            Geometry(@[@40, @100, @200, @100], @[@0, @0, @0, @844]),
            Geometry(@[@40, @100, @200, @100], @[@0, @0, @-80, @844]),
            Geometry(@[@(DBL_MAX), @100, @(DBL_MAX), @100], @[@0, @0, @80, @844])];
        for(NSUInteger i = 0; i < badExtents.count; i++)
        {
            NSMutableDictionary *wire = WireNode(3); wire[@"geometry"] = badExtents[i];
            RejectWire(WireFrame(wire), [NSString stringWithFormat:@"invalid_extents_%lu", (unsigned long)i], observed);
        }
    });
    scenario(@"v3_inconsistent_rect_child_or_pixel_geometry_rejects_frame", ^(NSMutableDictionary *evidence) {
        NSMutableArray *observed = [NSMutableArray array]; evidence[@"cases"] = observed;
        NSMutableDictionary *bad = WireNode(3); bad[@"rect"] = @[@40, @100, @41, @100];
        RejectWire(WireFrame(bad), @"rect_disagrees_with_clip", observed);
        bad = WireNode(3); bad[@"geometry"] = Geometry(@[@40, @100, @200, @100], @[@300, @300, @40, @40]);
        RejectWire(WireFrame(bad), @"empty_intersection_with_nonzero_rect", observed);
        NSMutableDictionary *parent = WireNode(2); parent[@"children"] = @[bad];
        RejectWire(WireFrame(parent), @"invalid_child_rejects_entire_frame", observed);
        NSMutableDictionary *frame = WireFrame(WireNode(2)); frame[@"pixelNodes"] = @[bad];
        RejectWire(frame, @"invalid_pixel_node_rejects_entire_frame", observed);
    });
    scenario(@"future_versions_and_legacy_geometry_smuggling_rejected", ^(NSMutableDictionary *evidence) {
        NSMutableArray *observed = [NSMutableArray array]; evidence[@"cases"] = observed;
        for(id version in @[@4, @99, @YES, @3.0, @"3", NSNull.null])
        {
            NSMutableDictionary *wire = WireNode(3); wire[@"nodeVersion"] = version;
            RejectWire(WireFrame(wire), [NSString stringWithFormat:@"version_%@_%s", version, [version isKindOfClass:NSNumber.class] ? [version objCType] : "object"], observed);
        }
        for(NSNumber *version in @[@1, @2])
        {
            NSMutableDictionary *wire = WireNode(version.integerValue);
            wire[@"geometry"] = Geometry(@[@40, @100, @200, @100], @[@0, @0, @80, @844]);
            RejectWire(WireFrame(wire), [NSString stringWithFormat:@"geometry_on_v%@", version], observed);
        }
        NSMutableDictionary *wire = WireNode(3); wire[@"unexpected"] = @YES;
        RejectWire(WireFrame(wire), @"unknown_v3_node_field", observed);
        wire = WireNode(3); [wire removeObjectForKey:@"enabled"];
        RejectWire(WireFrame(wire), @"missing_v3_enabled", observed);
    });
    scenario(@"legacy_v1_v2_mixed_tree_and_pixels_roundtrip_lossless", ^(NSMutableDictionary *evidence) {
        NSMutableDictionary *v1 = WireNode(1), *v2 = WireNode(2), *disabled = WireNode(2), *unknown = WireNode(2);
        v1[@"identifier"] = @"legacy"; v1[@"children"] = @[v2]; v2[@"enabled"] = @YES;
        disabled[@"identifier"] = @"disabled"; disabled[@"enabled"] = @NO; unknown[@"identifier"] = @"unknown";
        NSMutableDictionary *frame = WireFrame(v1); frame[@"nodes"] = @[v1, disabled]; frame[@"pixelNodes"] = @[unknown];
        NSError *error = nil; PGStepScreen *decoded = [PGObservationTrace screenFromFrame:frame error:&error];
        Check(decoded != nil && error == nil, @"legacy v1/v2 fixture must decode");
        NSDictionary *encoded = [PGObservationTrace frameForScreen:decoded]; evidence[@"frame"] = encoded;
        Check([encoded isEqual:frame], @"v1/v2 re-encoding must preserve versions, all fields and null/true/false enabled evidence exactly");
        for(PGElementNode *node in [PGElementNode flattenedNodes:decoded.nodes]) HasGeometry(node, NO);
        HasGeometry(decoded.pixelNodes.firstObject, NO);
    });
    scenario(@"valid_geometry_never_releases_protected_scene", ^(NSMutableDictionary *evidence) {
        NSMutableArray *observed = [NSMutableArray array]; evidence[@"scenes"] = observed;
        for(NSString *scene in @[@"paywall", @"login", @"ad", @"system_picker", @"unreadable"])
        {
            PGResetTestTransport();
            PGElementNode *node = Node(@[@40, @100, @40, @100], Geometry(@[@40, @100, @200, @100], @[@0, @0, @80, @844]));
            PGTestElements = @[Live(node, CGRectMake(40, 100, 200, 100))];
            PGExecutionPolicy *policy = [[PGExecutionPolicy alloc] initWithAllowsRestart:NO]; [policy holdForScene:scene];
            NSMutableDictionary *one = [NSMutableDictionary dictionary]; [observed addObject:one]; one[@"scene"] = scene;
            NSDictionary *run = Execute([PGOperate clickOnNode:node], @[node], policy, one); Reject(run, PGOperateResultSkipped);
            Check([Event(run, @"action_blocked")[@"reason"] isEqual:@"protected_scene"] && PGTestQueryCount == 0 &&
                PGTestElementSnapshotCount == 0 && policy.protectedScene, @"geometry is not scene authorization and must not even start element resolution");
        }
    });
    scenario(@"geometry_preserves_purchase_destructive_disabled_filters", ^(NSMutableDictionary *evidence) {
        NSMutableArray *observed = [NSMutableArray array]; evidence[@"cases"] = observed;
        for(NSString *mode in @[@"purchase", @"destructive", @"disabled"])
        {
            PGResetTestTransport();
            PGElementNode *node = Node(@[@40, @100, @40, @100], Geometry(@[@40, @100, @200, @100], @[@0, @0, @80, @844]));
            if([mode isEqual:@"purchase"]) node.label = @"Subscribe $9.99";
            if([mode isEqual:@"destructive"]) { node.identifier = @"deleteAccount"; node.label = @"Delete account"; }
            if([mode isEqual:@"disabled"]) node.enabled = @NO;
            BOOL selected = [PGActionFilter includeNode:node kind:PGActionFilterEnabled visits:0];
            NSMutableDictionary *one = [@{@"mode": mode, @"selected": @(selected)} mutableCopy]; [observed addObject:one];
            Check(!selected, @"a valid clipped box cannot bypass purchase, destructive or known-disabled selection rules");
            if([mode isEqual:@"purchase"]) continue; // Purchase denial is a selection contract, not a new player policy.
            XCUIElement *live = Live(node, CGRectMake(40, 100, 200, 100)); live.enabled = ![mode isEqual:@"disabled"];
            PGTestElements = @[live]; NSDictionary *run = Click(node, @[node], one);
            Reject(run, [mode isEqual:@"destructive"] ? PGOperateResultSkipped : PGOperateResultTargetNotFound);
        }
    });
    scenario(@"unknown_geometry_never_infers_visibility_or_ancestor_clip", ^(NSMutableDictionary *evidence) {
        NSMutableDictionary *child = [Item(@"primary", @"Open details", @[@40, @100, @200, @100], nil) mutableCopy];
        NSMutableDictionary *info = [child[@"elem_info"] mutableCopy]; [info removeObjectForKey:@"visible"]; child[@"elem_info"] = info;
        NSMutableDictionary *parent = [Item(@"parent", @"Container", @[@40, @100, @40, @100], nil) mutableCopy]; parent[@"children"] = @[child];
        NSArray<PGElementNode *> *nodes = [PGElementNode nodesFromResult:@[parent]]; PGElementNode *node = [nodes.firstObject children].firstObject;
        Check(node != nil && !node.visible && [PGGeometryRectValues(node.rect) isEqual:@[@40, @100, @200, @100]], @"unknown child geometry/visibility must not be inferred from parent bounds or visible parent");
        HasGeometry(node, NO);
        Check(![PGActionFilter includeNode:node kind:PGActionFilterValid visits:0], @"missing visibility stays unselectable");
        NSDictionary *frame = [PGObservationTrace frameForScreen:Screen(nodes)];
        NSDictionary *wire = [[frame[@"nodes"] firstObject][@"children"] firstObject]; evidence[@"encoded_child"] = wire ?: @{};
        Check([wire[@"nodeVersion"] isEqual:@2] && wire[@"geometry"] == nil && [wire[@"visible"] isEqual:@NO], @"codec must not invent visible or clip evidence");
        // Missing legacy visible projects to false. The visibility admission
        // slice now preserves that negative at the common policy as well, with
        // no inferred parent bounds and no query or stale-coordinate fallback.
        NSMutableDictionary *legacy = [NSMutableDictionary dictionary]; evidence[@"legacy_execution"] = legacy;
        PGTestElements = @[Live(node, CGRectMake(40, 100, 200, 100))];
        Reject(Click(node, @[node], legacy), PGOperateResultSkipped);
        Check(PGTestQueryCount==0 && PGTestElementSnapshotCount==0,@"source absence must reject before querying");
        PGResetTestTransport();
        PGElementNode *explicit = Node(@[@40, @100, @40, @100], Geometry(@[@40, @100, @200, @100], @[@0, @0, @80, @844]));
        explicit.visible = NO; HasGeometry(explicit, YES);
        Check(![PGActionFilter includeNode:explicit kind:PGActionFilterValid visits:0], @"even explicit geometry is not proof of visibility");
        PGTestElements = @[Live(explicit, CGRectMake(40, 100, 200, 100))];
        NSMutableDictionary *hidden = [NSMutableDictionary dictionary]; evidence[@"declared_invisible_execution"] = hidden;
        Reject(Click(explicit, @[explicit], hidden), PGOperateResultSkipped);
        Check(PGTestQueryCount == 0 && PGTestElementSnapshotCount == 0,
            @"known invisible source geometry must deny before querying; a fresh frame cannot guess hidden evidence away");
    });
    scenario(@"canonical_stub_round_rect_and_v3_accept_fractional_sources", ^(NSMutableDictionary *evidence) {
        // Literal producer outputs from stub.m's rectDictionary: (round), not
        // rects manufactured with matchesRect or a second geometry algorithm.
        NSArray *fixtures = @[
            @{@"name": @"positive_fractional", @"rect": @[@40, @101, @61, @101],
                @"geometry": Geometry(@[@40.25, @100.75, @200.5, @100.5], @[@0, @0, @100.75, @844])},
            @{@"name": @"negative_half_point", @"rect": @[@-21, @-6, @80, @90],
                @"geometry": Geometry(@[@-40.75, @-10.25, @100.5, @100.5], @[@-20.5, @-5.75, @80.25, @90])}];
        NSMutableArray *observed = [NSMutableArray array], *failed = [NSMutableArray array]; evidence[@"cases"] = observed;
        for(NSDictionary *fixture in fixtures)
        {
            NSMutableDictionary *one = [fixture mutableCopy]; [observed addObject:one];
            BOOL sourceAccepted = NO, sourceRoundtrip = NO, wireRoundtrip = NO;
            @try
            {
                NSArray<PGElementNode *> *nodes = [PGElementNode nodesFromResult:@[Item(@"primary", @"Open details", fixture[@"rect"], fixture[@"geometry"])]];
                one[@"source_nodes"] = @(nodes.count);
                sourceAccepted = nodes.count == 1 && [PGGeometryRectValues(nodes.firstObject.rect) isEqual:fixture[@"rect"]];
                if(sourceAccepted)
                {
                    HasGeometry(nodes.firstObject, YES);
                    NSDictionary *encoded = [PGObservationTrace frameForScreen:Screen(nodes)]; one[@"source_frame"] = encoded;
                    NSDictionary *nodeWire = [encoded[@"nodes"] firstObject];
                    sourceRoundtrip = [nodeWire[@"nodeVersion"] isEqual:@3] && [nodeWire[@"geometry"] isEqual:fixture[@"geometry"]] &&
                        [nodeWire[@"rect"] isEqual:fixture[@"rect"]] && [PGObservationTrace screenFromFrame:encoded error:NULL] != nil;
                }
            }
            @catch(NSException *exception) { sourceAccepted = NO; one[@"source_exception"] = exception.name; }
            @try
            {
                NSMutableDictionary *nodeWire = WireNode(3); nodeWire[@"rect"] = fixture[@"rect"]; nodeWire[@"geometry"] = fixture[@"geometry"];
                NSDictionary *frame = WireFrame(nodeWire); NSError *error = nil;
                PGStepScreen *decoded = [PGObservationTrace screenFromFrame:frame error:&error];
                one[@"wire_accepted"] = @(decoded != nil); one[@"wire_error"] = error.localizedDescription ?: @"";
                wireRoundtrip = decoded != nil && error == nil && [[PGObservationTrace frameForScreen:decoded] isEqual:frame];
            }
            @catch(NSException *exception) { one[@"wire_exception"] = exception.name; }
            one[@"source_accepted"] = @(sourceAccepted); one[@"source_roundtrip"] = @(sourceRoundtrip); one[@"wire_roundtrip"] = @(wireRoundtrip);
            if(!sourceAccepted || !sourceRoundtrip || !wireRoundtrip) [failed addObject:fixture[@"name"]];
        }
        evidence[@"failed_cases"] = failed;
        Check(failed.count == 0, @"real Stub round outputs must survive source parsing and lossless v3 replay; inspect both recorded fixtures");
    });
    scenario(@"declared_geometry_strict_rect_rejects_raw_values_preserves_siblings", ^(NSMutableDictionary *evidence) {
        NSArray *keys = @[@"left", @"top", @"width", @"height"];
        // The zero intersection catches absent/non-dictionary/partial rects
        // accidentally defaulted to zero. The positive fixture catches coercion
        // of boolean, numeric-string and fractional declarations into a match.
        NSArray *fixtures = @[
            @{@"name": @"ordinary", @"rect": @[@1, @100, @40, @100],
                @"geometry": Geometry(@[@1, @100, @40, @100], @[@0, @0, @390, @844])},
            @{@"name": @"subpoint_zero", @"rect": @[@0, @0, @0, @0],
                @"geometry": Geometry(@[@0, @20, @0.5, @50], @[@0, @0, @390, @844])}];
        NSMutableArray *cases = [NSMutableArray array];
        for(NSDictionary *fixture in fixtures)
        {
            NSArray *values = fixture[@"rect"];
            NSDictionary *base = @{keys[0]: values[0], keys[1]: values[1], keys[2]: values[2], keys[3]: values[3]};
            [cases addObject:@{@"name": [fixture[@"name"] stringByAppendingString:@"_missing_rect"], @"fixture": fixture, @"omit_rect": @YES}];
            for(NSDictionary *bad in @[@{@"kind": @"empty", @"value": @{}}, @{@"kind": @"null", @"value": NSNull.null},
                @{@"kind": @"array", @"value": @[]}, @{@"kind": @"bool", @"value": @YES}, @{@"kind": @"string", @"value": @"rect"}])
                [cases addObject:@{@"name": [NSString stringWithFormat:@"%@_rect_%@", fixture[@"name"], bad[@"kind"]],
                    @"fixture": fixture, @"rect": bad[@"value"]}];
            for(NSUInteger component = 0; component < keys.count; component++)
            {
                NSString *key = keys[component]; NSMutableDictionary *missing = [base mutableCopy]; [missing removeObjectForKey:key];
                [cases addObject:@{@"name": [NSString stringWithFormat:@"%@_%@_missing", fixture[@"name"], key], @"fixture": fixture, @"rect": missing}];
                NSArray *badValues = @[
                    @{@"kind": @"empty_string", @"value": @""}, @{@"kind": @"empty_object", @"value": @{}},
                    @{@"kind": @"null", @"value": NSNull.null}, @{@"kind": @"array", @"value": @[]},
                    @{@"kind": @"bool_true", @"value": @YES}, @{@"kind": @"bool_false", @"value": @NO},
                    @{@"kind": @"numeric_string", @"value": [values[component] stringValue]},
                    @{@"kind": @"numeric_prefix_string", @"value": [[values[component] stringValue] stringByAppendingString:@"junk"]},
                    @{@"kind": @"fractional", @"value": @([values[component] doubleValue] + 0.75)},
                    @{@"kind": @"nan", @"value": @(NAN)}, @{@"kind": @"positive_infinity", @"value": @(INFINITY)},
                    @{@"kind": @"negative_infinity", @"value": @(-INFINITY)},
                    @{@"kind": @"positive_overflow", @"value": @((unsigned long long)NSIntegerMax + 1ULL)},
                    @{@"kind": @"negative_overflow", @"value": @((double)NSIntegerMin - 4096.0)},
                    @{@"kind": @"double_overflow", @"value": @(DBL_MAX)}];
                for(NSDictionary *bad in badValues)
                {
                    NSMutableDictionary *rect = [base mutableCopy]; rect[key] = bad[@"value"];
                    [cases addObject:@{@"name": [NSString stringWithFormat:@"%@_%@_%@", fixture[@"name"], key, bad[@"kind"]],
                        @"fixture": fixture, @"rect": rect}];
                }
            }
        }
        NSDictionary *siblingGeometry = Geometry(@[@250, @400, @80, @40], @[@0, @0, @390, @844]);
        NSDictionary *before = Item(@"before", @"Before", @[@250, @400, @80, @40], siblingGeometry);
        NSDictionary *after = Item(@"after", @"After", @[@250, @400, @80, @40], siblingGeometry);
        NSDictionary *child = Item(@"invalid.child", @"Child", @[@250, @400, @80, @40], siblingGeometry);
        NSMutableArray *observed = [NSMutableArray array], *failed = [NSMutableArray array]; evidence[@"cases"] = observed;
        for(NSDictionary *test in cases)
        {
            NSDictionary *fixture = test[@"fixture"];
            NSMutableDictionary *item = [Item(@"invalid", @"Invalid source", fixture[@"rect"], fixture[@"geometry"]) mutableCopy];
            NSMutableDictionary *info = [item[@"elem_info"] mutableCopy];
            if([test[@"omit_rect"] boolValue]) [info removeObjectForKey:@"rect"]; else info[@"rect"] = test[@"rect"];
            item[@"elem_info"] = info; item[@"children"] = @[child];
            // Descriptions keep NaN/infinity input evidence JSON-safe. A thrown
            // conversion is rejected=false, never evidence of correct pruning.
            NSMutableDictionary *one = [@{@"name": test[@"name"], @"geometry": fixture[@"geometry"],
                @"raw_rect": [test[@"omit_rect"] boolValue] ? @"<missing>" : [test[@"rect"] description],
                @"rejected": @NO, @"siblings_preserved": @NO, @"threw": @NO} mutableCopy];
            [observed addObject:one];
            @try
            {
                NSArray<PGElementNode *> *nodes = [PGElementNode nodesFromResult:@[before, item, after]];
                NSMutableArray *identifiers = [NSMutableArray array];
                for(PGElementNode *node in [PGElementNode flattenedNodes:nodes]) [identifiers addObject:node.identifier ?: @""];
                BOOL siblings = [identifiers containsObject:@"before"] && [identifiers containsObject:@"after"];
                BOOL rejected = nodes.count == 2 && [identifiers isEqual:@[@"before", @"after"]];
                one[@"identifiers"] = identifiers; one[@"root_count"] = @(nodes.count);
                one[@"siblings_preserved"] = @(siblings); one[@"rejected"] = @(rejected);
            }
            @catch(NSException *exception)
            {
                one[@"threw"] = @YES; one[@"exception"] = exception.name; one[@"exception_reason"] = exception.reason ?: @"";
            }
            if(![one[@"rejected"] boolValue]) [failed addObject:test[@"name"]];
        }
        NSMutableArray *legacyObserved = [NSMutableArray array], *legacyFailed = [NSMutableArray array]; evidence[@"legacy_cases"] = legacyObserved;
        NSArray *legacyCases = @[
            @{@"name": @"strings_and_fractional", @"rect": @{@"left": @"1junk", @"top": @100.75, @"width": @"40", @"height": @100}, @"expected": @[@1, @100, @40, @100]},
            @{@"name": @"boolean", @"rect": @{@"left": @YES, @"top": @100, @"width": @40, @"height": @100}, @"expected": @[@1, @100, @40, @100]},
            @{@"name": @"partial", @"rect": @{@"width": @40, @"height": @100}, @"expected": @[@0, @0, @40, @100]},
            @{@"name": @"empty", @"rect": @{}, @"expected": @[@0, @0, @0, @0]},
            @{@"name": @"null", @"rect": NSNull.null, @"expected": @[@0, @0, @0, @0]},
            @{@"name": @"array", @"rect": @[], @"expected": @[@0, @0, @0, @0]},
            @{@"name": @"missing", @"omit_rect": @YES, @"expected": @[@0, @0, @0, @0]}];
        for(NSDictionary *test in legacyCases)
        {
            NSMutableDictionary *item = [Item(@"legacy", @"Legacy", @[@1, @100, @40, @100], nil) mutableCopy];
            NSMutableDictionary *info = [item[@"elem_info"] mutableCopy];
            if([test[@"omit_rect"] boolValue]) [info removeObjectForKey:@"rect"]; else info[@"rect"] = test[@"rect"];
            item[@"elem_info"] = info;
            NSMutableDictionary *one = [@{@"name": test[@"name"], @"expected": test[@"expected"], @"preserved": @NO} mutableCopy]; [legacyObserved addObject:one];
            @try
            {
                NSArray<PGElementNode *> *nodes = [PGElementNode nodesFromResult:@[item]];
                BOOL preserved = nodes.count == 1 && [PGGeometryRectValues(nodes.firstObject.rect) isEqual:test[@"expected"]];
                if(preserved) HasGeometry(nodes.firstObject, NO);
                one[@"preserved"] = @(preserved); if(nodes.count) one[@"rect"] = PGGeometryRectValues(nodes.firstObject.rect);
            }
            @catch(NSException *exception) { one[@"preserved"] = @NO; one[@"exception"] = exception.name; }
            if(![one[@"preserved"] boolValue]) [legacyFailed addObject:test[@"name"]];
        }
        evidence[@"case_count"] = @(cases.count); evidence[@"failed_cases"] = failed; evidence[@"legacy_failed_cases"] = legacyFailed;
        Check(failed.count == 0 && legacyFailed.count == 0,
            [NSString stringWithFormat:@"strict rect rejected correctly: %lu/%lu; legacy preserved: %lu/%lu; all raw cases recorded before assertion",
                (unsigned long)(cases.count - failed.count), (unsigned long)cases.count,
                (unsigned long)(legacyCases.count - legacyFailed.count), (unsigned long)legacyCases.count]);
    });
    scenario(@"raw_identity_ambiguity_precedes_clip_in_both_candidate_orders", ^(NSMutableDictionary *evidence) {
        PGElementNode *node = Node(@[@0, @100, @10, @40], Geometry(@[@0, @100, @100, @40], @[@0, @100, @10, @40]));
        HasGeometry(node, YES);
        evidence[@"source_geometry"] = Geometry(@[@0, @100, @100, @40], @[@0, @100, @10, @40]);
        // Both named/enabled candidates qualify under the original full-frame
        // continuity rule: IoU is 1 and 89/111. Clip limits an eventual action;
        // it cannot remove a qualifying identity from the uniqueness check.
        NSArray *fixtures = @[
            @{@"name": @"inside_then_outside", @"origins": @[@0, @11], @"reason": @"ambiguous_target"},
            @{@"name": @"outside_then_inside", @"origins": @[@11, @0], @"reason": @"ambiguous_target"},
            @{@"name": @"single_outside", @"origins": @[@11], @"reason": @"outside_source_clip"}];
        NSMutableArray *observed = [NSMutableArray array], *failed = [NSMutableArray array]; evidence[@"cases"] = observed;
        for(NSDictionary *fixture in fixtures)
        {
            PGResetTestTransport();
            NSMutableArray<XCUIElement *> *candidates = [NSMutableArray array];
            NSMutableArray *frames = [NSMutableArray array];
            for(NSNumber *x in fixture[@"origins"])
            {
                CGRect frame = CGRectMake(x.doubleValue, 100, 100, 40);
                [candidates addObject:Live(node, frame)]; [frames addObject:Frame(frame)];
            }
            PGTestElements = candidates;
            NSMutableDictionary *one = [@{@"name": fixture[@"name"], @"candidate_frames": frames,
                @"expected_reason": fixture[@"reason"], @"passed": @NO} mutableCopy]; [observed addObject:one];
            @try
            {
                NSDictionary *run = Click(node, @[node], one);
                NSDictionary *binding = Event(run, @"target_binding"); one[@"binding"] = binding;
                Reject(run, PGOperateResultTargetNotFound);
                Check(EventCount(run, @"target_binding") == 1 && [binding[@"result"] isEqual:@"rejected"] &&
                    [binding[@"reason"] isEqual:fixture[@"reason"]] && [binding[@"candidates"] unsignedIntegerValue] == candidates.count,
                    @"two raw qualifying identities must be ambiguous in either order; one raw identity outside clip must retain outside_source_clip");
                Check(PGTestQueryCount == 1 && PGTestElementSnapshotCount == (NSInteger)candidates.count + (candidates.count == 1 ? 1 : 0),
                    @"ambiguity reads all candidates; a unique target gets its final snapshot before clip denial, without retry");
                one[@"passed"] = @YES;
            }
            @catch(NSException *exception)
            {
                one[@"failure"] = exception.reason ?: exception.name;
                [failed addObject:fixture[@"name"]];
            }
        }
        evidence[@"failed_cases"] = failed;
        Check(failed.count == 0, @"raw uniqueness/clip ordering failed; all three independent player runs and receipts are recorded");
    });
    return results;
}
