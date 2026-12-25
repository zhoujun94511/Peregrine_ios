#import "hit_test_evidence_scenarios.h"
#import "../fixtures/hit_fixture_targets.h"
#import "PGOperatePlayer.h"
#import "PGTargetBinding.h"
#import "PGActionFilter.h"
#import "PGActionTiming.h"
#import "PGObservationTrace.h"
#import "PGStepScreen.h"
#import "PGOverlayGate.h"
#import "PGVisualControlEvidence.h"
#import <CoreFoundation/CoreFoundation.h>
#include <float.h>
#include <math.h>
#include <string.h>

// Only the new getter is declared dynamically. Do not import a new component,
// synthesize evidence, swizzle production, or replace a production decision.
@protocol PGHitScenarioNodeAPI <NSObject>
@property (nonatomic, readonly, nullable) id hitTest;
@end
@protocol PGHitScenarioReceiptAPI <NSObject>
@property (nonatomic, copy, readonly) NSString *executionID;
@property (nonatomic, readonly) BOOL injectionAttempted;
@property (nonatomic, readonly) XCUIApplicationState finalState;
@property (nonatomic, readonly) NSTimeInterval finishedAt;
@end
@protocol PGHitScenarioPlayerAPI <NSObject>
+ (PGOperateResult)traceOperate:(PGOperate *)operate nodes:(NSArray *)nodes
    inApp:(XCUIApplication *)application cases:(PGCaseSchedule *)cases log:(PGEventLog *)log
    timeoutMillis:(NSInteger)timeoutMillis resolveElement:(BOOL)resolveElement
    screen:(CGSize)screen policy:(PGExecutionPolicy *)policy receipt:(id __autoreleasing *)receipt;
@end

@interface PGHitScenarioClockPlayer : PGOperatePlayer
@end
@implementation PGHitScenarioClockPlayer
+ (PGActionTiming *)actionTiming
{
    return [[PGActionTiming alloc] initWithClock:^NSTimeInterval { return PGTestUptime; }];
}
@end

static void Check(BOOL condition, NSString *reason)
{
    if(!condition) @throw [NSException exceptionWithName:@"HitTestEvidenceScenario" reason:reason userInfo:nil];
}
static BOOL Near(double a, double b) { return isfinite(a) && isfinite(b) && fabs(a - b) <= 1e-6; }
static BOOL PGHitIsBoolean(id value)
{
    return [value isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID();
}
static NSArray *PGHitRectValues(PGElementRect r) { return @[@(r.left), @(r.top), @(r.width), @(r.height)]; }
static NSDictionary *Geometry(void) { return @{@"frame": @[@40.0, @100.0, @200.0, @100.0], @"clip": @[@0.0, @0.0, @80.0, @844.0]}; }
static NSDictionary *HitAt(id point, id reachable) { return @{@"basis": @"uikit_hit_test", @"point": point, @"reachable": reachable}; }
static NSDictionary *Hit(BOOL reachable) { return HitAt(@[@60.0, @150.0], @(reachable)); }
static NSDictionary *Item(NSString *identifier, NSString *label, NSArray *rect, id geometry, id hit)
{
    NSMutableDictionary *info = [@{@"type": @"Button", @"identifier": identifier, @"label": label,
        @"value": @"", @"controller": @"Evidence.Page", @"visible": @YES, @"interactive": @YES,
        @"clickable": @YES, @"scrollable": @NO, @"sheet": @NO, @"enabled": @YES,
        @"rect": @{@"left": rect[0], @"top": rect[1], @"width": rect[2], @"height": rect[3]}} mutableCopy];
    if(geometry != nil) info[@"geometry"] = geometry;
    if(hit != nil) info[@"hit_test"] = hit;
    return @{@"elem_info": info, @"children": @[]};
}
static NSMutableDictionary *Changed(NSDictionary *item, NSDictionary *changes)
{
    NSMutableDictionary *copy = [item mutableCopy], *info = [item[@"elem_info"] mutableCopy];
    [info addEntriesFromDictionary:changes]; copy[@"elem_info"] = info; return copy;
}
static PGElementNode *Parsed(NSDictionary *item)
{
    NSArray *nodes = [PGElementNode nodesFromResult:@[item]];
    Check(nodes.count == 1, @"valid source JSON must survive the production parser");
    return nodes.firstObject;
}
static PGElementNode *Node(id hit) { return Parsed(Item(@"primary", @"Open details", @[@40, @100, @40, @100], Geometry(), hit)); }
static id HitObject(PGElementNode *node)
{
    return [node respondsToSelector:@selector(hitTest)] ? [(id<PGHitScenarioNodeAPI>)node hitTest] : nil;
}
static void HasHit(PGElementNode *node, BOOL expected)
{
    id hit = HitObject(node);
    if(expected)
    {
        Class cls = NSClassFromString(@"PGHitTestEvidence");
        Check(cls != Nil && hit != nil && [hit isKindOfClass:cls], @"declared hit_test must retain a real PGHitTestEvidence, not an untyped dictionary");
    }
    else Check(hit == nil, @"missing hit_test must remain unknown; geometry/visible/enabled cannot invent it");
}
static XCUIApplication *Application(XCUIApplicationState state)
{
    XCUIApplication *app = [XCUIApplication new]; app.state = state; app.frame = CGRectMake(0, 0, 390, 844);
    XCUIElement *keyboard = [XCUIElement new]; keyboard.exists = YES;
    app.keyboards = [XCUIElementQuery new]; app.keyboards.allElementsBoundByIndex = @[keyboard]; return app;
}
static XCUIElement *Live(PGElementNode *node, CGRect frame, XCUIElementType type)
{
    XCUIElement *element = [XCUIElement new]; element.identifier = node.identifier; element.label = node.label;
    element.frame = frame; element.elementType = type; element.exists = YES; element.enabled = YES; return element;
}
static void StandardLive(PGElementNode *node) { PGTestElements = @[Live(node, CGRectMake(40, 100, 200, 100), XCUIElementTypeButton)]; }
static PGExecutionPolicy *Policy(void) { return [[PGExecutionPolicy alloc] initWithAllowsRestart:NO]; }
static PGOperate *Bare(NSInteger x, NSInteger y)
{
    return [PGOperate operateFromDictionary:@{@"act": @"CLICK", @"pos": @[@(x), @(y), @1, @1]}];
}
static PGOperate *Query(PGElementNode *node, NSString *act, BOOL identifier, BOOL text)
{
    PGOperate *operate = [PGOperate clickOnNode:node]; operate.act = act;
    operate.queryIdentifier = identifier ? node.identifier : nil; operate.queryText = text ? node.label : nil;
    return operate;
}
static NSArray *Records(NSString *path)
{
    NSString *contents = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
    Check(contents != nil, @"production event log must be readable");
    NSMutableArray *events = [NSMutableArray array];
    for(NSString *line in [contents componentsSeparatedByString:@"\n"])
    {
        if(!line.length) continue;
        id event = [NSJSONSerialization JSONObjectWithData:[line dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL];
        Check([event isKindOfClass:NSDictionary.class], @"production events must remain JSON"); [events addObject:event];
    }
    return events;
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
static NSDictionary *RunState(PGOperate *operate, NSArray *nodes, BOOL resolve, PGExecutionPolicy *policy,
                              XCUIApplicationState state, NSMutableDictionary *evidence)
{
    NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    PGEventLog *log = [[PGEventLog alloc] initWithDirectory:directory];
    PGCaseSchedule *cases = [[PGCaseSchedule alloc] initWithCases:@[@{@"timeout": @120}]];
    PGTestSnapshotNodes = nodes;
    // Snapshot fallback has no dedicated counter in the shared boundary. Its
    // nonzero latency makes an accidental fallback observable even at query=0.
    PGTestQueryMillis = 37; PGTestInjectionMillis = 19; PGTestTextMillis = 23;
    double transportBefore = PGTestUptime, before = NSProcessInfo.processInfo.systemUptime;
    BOOL supported = [PGHitScenarioClockPlayer respondsToSelector:@selector(traceOperate:nodes:inApp:cases:log:timeoutMillis:resolveElement:screen:policy:receipt:)];
    id receipt = [NSObject new];
    @try
    {
        PGOperateResult result;
        if(supported)
            result = [(Class<PGHitScenarioPlayerAPI>)PGHitScenarioClockPlayer.class traceOperate:operate nodes:nodes
                inApp:Application(state) cases:cases log:log timeoutMillis:8000 resolveElement:resolve
                screen:CGSizeMake(390, 844) policy:policy receipt:&receipt];
        else
        {
            receipt = nil;
            result = [PGHitScenarioClockPlayer traceOperate:operate nodes:nodes inApp:Application(state) cases:cases log:log
                timeoutMillis:8000 resolveElement:resolve screen:CGSizeMake(390, 844) policy:policy];
        }
        double after = NSProcessInfo.processInfo.systemUptime; [log finish];
        NSMutableDictionary *facts = [@{@"result": @(result), @"fail_count": @(cases.failCount), @"events": Records(log.filePath),
            @"queries": @(PGTestQueryCount), @"snapshots": @(PGTestElementSnapshotCount),
            @"identifier_queries": @(PGTestMatchingIdentifierCount), @"hittable_reads": @(PGTestHittableReadCount),
            @"taps": @(PGTestTapCount), @"texts": @(PGTestTextCount), @"points": [PGTestInjectionPoints copy],
            @"typed_texts": [PGTestTypedTexts copy], @"launches": @(PGTestLaunchCount), @"terminates": @(PGTestTerminateCount),
            @"transport_elapsed": @(PGTestUptime - transportBefore), @"receipt_supported": @(supported),
            @"resolve_element": @(resolve), @"expected_state": @(state), @"before": @(before), @"after": @(after)} mutableCopy];
        Class cls = NSClassFromString(@"PGExecutionReceipt");
        BOOL valid = cls != Nil && [receipt isKindOfClass:cls]; facts[@"receipt_present"] = @(valid);
        if(valid)
        {
            id<PGHitScenarioReceiptAPI> value = receipt;
            facts[@"receipt"] = @{@"execution_id": value.executionID ?: @"", @"injection_attempted": @(value.injectionAttempted),
                @"final_state": @(value.finalState), @"finished_at": @(value.finishedAt)};
        }
        // Export JSON facts before assertions so a red baseline has transport
        // and receipt evidence, even when it has no new getter at all.
        evidence[@"execution"] = [facts copy];
        facts[@"receipt_object"] = receipt ?: NSNull.null; return facts;
    }
    @finally { [log finish]; [[NSFileManager defaultManager] removeItemAtPath:directory error:NULL]; }
}
static NSDictionary *Run(PGOperate *operate, NSArray *nodes, BOOL resolve, PGExecutionPolicy *policy, NSMutableDictionary *evidence)
{
    return RunState(operate, nodes, resolve, policy, XCUIApplicationStateRunningForeground, evidence);
}
static void Receipt(NSDictionary *run, BOOL attempted)
{
    id<PGHitScenarioReceiptAPI> receipt = run[@"receipt_object"];
    Class cls = NSClassFromString(@"PGExecutionReceipt");
    Check(cls != Nil && [(id)receipt isKindOfClass:cls], @"Player must replace the receipt outparam on every exit");
    Check(receipt.executionID.length > 0 && receipt.injectionAttempted == attempted &&
        receipt.finalState == [run[@"expected_state"] integerValue] && isfinite(receipt.finishedAt) &&
        receipt.finishedAt >= [run[@"before"] doubleValue] && receipt.finishedAt <= [run[@"after"] doubleValue],
        @"receipt must report actual injection ownership, final app state and completion uptime");
    NSDictionary *start = Event(run, @"action_start"), *end = Event(run, @"action_end");
    Check(EventCount(run, @"action_start") == 1 && EventCount(run, @"action_end") == 1 &&
        [start[@"execution_id"] isEqual:receipt.executionID] && [end[@"execution_id"] isEqual:receipt.executionID],
        @"exactly one action_start/action_end pair must share the receipt execution ID");
    Check(PGHitIsBoolean(end[@"injection_attempted"]) && [end[@"injection_attempted"] boolValue] == attempted,
        @"action_end must agree with receipt using a real JSON boolean");
    Check([run[@"hittable_reads"] integerValue] == 0, @"no isHittable/activation-point probe is permitted");
}
static void NoInjection(NSDictionary *run, PGOperateResult expected)
{
    // Check receipt independently before result checks: receipt evidence is a
    // required part of denial, not inferred from a zero gesture counter.
    Receipt(run, NO);
    Check([run[@"result"] integerValue] == expected && [run[@"fail_count"] integerValue] == (expected == PGOperateResultSkipped ? 0 : 1),
        @"denial must preserve skipped versus failed accounting");
    Check([run[@"taps"] integerValue] == 0 && [run[@"texts"] integerValue] == 0 && [run[@"points"] count] == 0 &&
        [run[@"typed_texts"] count] == 0 && [run[@"launches"] integerValue] == 0 && [run[@"terminates"] integerValue] == 0,
        @"denial must make zero injection attempts, including typing and lifecycle actions");
}
static void Blocked(NSDictionary *run, NSString *reason)
{
    NoInjection(run, PGOperateResultSkipped);
    Check(EventCount(run, @"action_blocked") == 1 && [Event(run, @"action_blocked")[@"reason"] isEqual:reason],
        @"policy must log the precise denial reason exactly once");
    Check([run[@"queries"] integerValue] == 0 && [run[@"snapshots"] integerValue] == 0 &&
        [run[@"identifier_queries"] integerValue] == 0 && Near([run[@"transport_elapsed"] doubleValue], 0) &&
        EventCount(run, @"target_binding") == 0,
        @"policy denial must precede binding, snapshot fallback and all device preparation");
}
static void Success(NSDictionary *run, NSArray *point, NSInteger queries)
{
    Receipt(run, YES);
    Check([run[@"result"] integerValue] == PGOperateResultSuccess && [run[@"fail_count"] integerValue] == 0 &&
        [run[@"taps"] integerValue] == 1 && [run[@"texts"] integerValue] == 0 && [run[@"points"] count] == 1 &&
        [run[@"queries"] integerValue] == queries, @"allowed action must reach real Player/transport exactly once");
    NSArray *actual = [run[@"points"] firstObject];
    Check(actual.count == 2, @"transport must record a point");
    if(point) Check(Near([actual[0] doubleValue], [point[0] doubleValue]) && Near([actual[1] doubleValue], [point[1] doubleValue]),
        @"actual transport point must preserve the expected double precision center");
}
static void Binding(NSDictionary *run, NSString *reason, NSString *sourceHit, NSUInteger snapshots)
{
    NSDictionary *event = Event(run, @"target_binding");
    NSString *result = [reason isEqual:@"verified"] ? @"verified" : @"rejected";
    Check(EventCount(run, @"target_binding") == 1 && [event[@"reason"] isEqual:reason] &&
        [event[@"result"] isEqual:result], @"real binding must log its result and reason");
    Check([event[@"source_hit_test"] isEqual:sourceHit], @"binding must distinguish target hit evidence from unknown evidence");
    if([sourceHit isEqual:@"unknown"]) Check([event[@"visibility"] isEqual:@"unverified"], @"geometry alone is not proof of visibility");
    Check([run[@"queries"] integerValue] == 1 && [run[@"snapshots"] unsignedIntegerValue] == snapshots,
        @"binding must retain bounded candidate queries/snapshot reads");
}
// Every matrix row runs even if another row fails. This keeps frozen-baseline
// evidence reviewable instead of stopping on the first malformed input.
static void Matrix(NSMutableDictionary *evidence, NSArray<NSDictionary *> *cases,
                   void (^body)(NSDictionary *, NSMutableDictionary *))
{
    NSMutableArray *observed = [NSMutableArray array], *failed = [NSMutableArray array]; evidence[@"cases"] = observed;
    for(NSDictionary *fixture in cases)
    {
        PGResetTestTransport();
        NSMutableDictionary *one = [@{@"name": fixture[@"name"] ?: @"", @"passed": @NO} mutableCopy]; [observed addObject:one];
        @try { body(fixture, one); one[@"passed"] = @YES; }
        @catch(NSException *exception) { one[@"reason"] = exception.reason ?: exception.name; [failed addObject:one[@"name"]]; }
    }
    evidence[@"case_count"] = @(cases.count); evidence[@"failed_cases"] = failed;
    Check(failed.count == 0, [NSString stringWithFormat:@"%lu/%lu matrix rows failed; all rows recorded", (unsigned long)failed.count, (unsigned long)cases.count]);
}
static NSArray *Identifiers(NSArray *nodes)
{
    NSMutableArray *ids = [NSMutableArray array];
    for(PGElementNode *node in [PGElementNode flattenedNodes:nodes]) [ids addObject:node.identifier ?: @""];
    return ids;
}
static void Pruned(NSDictionary *invalid, NSMutableDictionary *evidence)
{
    NSDictionary *before = Item(@"before", @"Before", @[@40, @100, @40, @100], Geometry(), nil);
    NSDictionary *after = Item(@"after", @"After", @[@40, @100, @40, @100], Geometry(), nil);
    NSMutableDictionary *parent = [invalid mutableCopy];
    parent[@"children"] = @[Item(@"invalid.child", @"Child", @[@40, @100, @40, @100], Geometry(), Hit(YES))];
    // Invalid values such as NaN are descriptions in exported facts only.
    evidence[@"raw_input"] = [parent description];
    NSArray *nodes = [PGElementNode nodesFromResult:@[before, parent, after]];
    evidence[@"identifiers"] = Identifiers(nodes); evidence[@"root_count"] = @(nodes.count);
    Check(nodes.count == 2 && [Identifiers(nodes) isEqual:@[@"before", @"after"]],
        @"declared malformed hit_test must discard its node and entire subtree while preserving both siblings; no legacy fallback");
}
static PGStepScreen *Screen(NSArray *nodes)
{
    PGStepScreen *screen = [PGStepScreen new]; screen.nodes = nodes; screen.pixelNodes = @[];
    screen.observationID = @"hit-evidence"; screen.captureStartedAt = 100; screen.source = @"stub";
    screen.activity = @"Evidence.Page"; screen.screenSize = CGSizeMake(390, 844); screen.pixelSize = screen.screenSize;
    screen.usePoints = YES; screen.hierarchyInspected = YES; screen.fingerprint = 17; return screen;
}
// Literal v4 wire, independent of both source JSON parsing and the encoder.
static NSMutableDictionary *Wire4(BOOL reachable)
{
    NSString *json = @"{\"nodeVersion\":4,\"type\":\"Button\",\"identifier\":\"primary\",\"label\":\"Open details\","
        "\"value\":\"\",\"controller\":\"Evidence.Page\",\"path\":\"primary\",\"rect\":[40,100,40,100],"
        "\"visible\":true,\"interactive\":true,\"clickable\":true,\"scrollable\":false,\"sheet\":false,"
        "\"enabled\":true,\"geometry\":{\"frame\":[40.0,100.0,200.0,100.0],\"clip\":[0.0,0.0,80.0,844.0]},"
        "\"hit_test\":{\"basis\":\"uikit_hit_test\",\"point\":[60.0,150.0],\"reachable\":false},\"children\":[]}";
    NSMutableDictionary *wire = [[NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL] mutableCopy];
    if(reachable) wire[@"hit_test"] = Hit(YES); return wire;
}
static NSMutableDictionary *Wire(NSInteger version)
{
    NSMutableDictionary *node = Wire4(NO);
    if(version < 4) [node removeObjectForKey:@"hit_test"];
    if(version < 3) [node removeObjectForKey:@"geometry"];
    if(version == 1) { [node removeObjectForKey:@"nodeVersion"]; [node removeObjectForKey:@"enabled"]; }
    else node[@"nodeVersion"] = @(version);
    return node;
}
static NSMutableDictionary *WireFrame(NSArray *nodes)
{
    return [@{@"complete": @YES, @"observationID": @"hit-evidence", @"captureStartedAt": @100.0,
        @"source": @"stub", @"screenSize": @[@390, @844], @"pixelSize": @[@390, @844], @"nodes": nodes,
        @"pixelNodes": @[], @"activity": @"Evidence.Page", @"fingerprint": @"0000000000000011", @"outside": @NO,
        @"hierarchyInspected": @YES, @"hierarchyUnread": @NO, @"usePoints": @YES, @"correctionDone": @NO} mutableCopy];
}
static PGStepScreen *Decode(NSDictionary *frame, NSMutableDictionary *evidence)
{
    NSError *error = nil; PGStepScreen *screen = [PGObservationTrace screenFromFrame:frame error:&error];
    evidence[@"decoded"] = @(screen != nil); evidence[@"codec_error"] = error.localizedDescription ?: @"";
    Check(screen != nil && error == nil, @"valid handwritten wire must decode without consulting the production encoder"); return screen;
}
static void RejectWire(NSDictionary *frame, NSMutableDictionary *evidence)
{
    NSError *error = nil; PGStepScreen *screen = [PGObservationTrace screenFromFrame:frame error:&error];
    evidence[@"rejected"] = @(screen == nil); evidence[@"codec_error"] = error.localizedDescription ?: @"";
    Check(screen == nil && error != nil, @"strict codec must reject the whole frame with an error, never prune or downgrade bad wire");
}
static void EncodedHit(PGElementNode *node, NSDictionary *expected, NSMutableDictionary *evidence)
{
    NSDictionary *frame = [PGObservationTrace frameForScreen:Screen(@[node])]; evidence[@"encoded_frame"] = frame;
    NSDictionary *encoded = [frame[@"nodes"] firstObject], *hit = encoded[@"hit_test"];
    Check([frame[@"complete"] boolValue] && [encoded[@"nodeVersion"] isEqual:@4] && encoded.count == Wire4(YES).count &&
        [hit isKindOfClass:NSDictionary.class] && hit.count == 3 && [hit isEqual:expected] &&
        [hit[@"basis"] isEqual:@"uikit_hit_test"] && PGHitIsBoolean(hit[@"reachable"]) && encoded[@"geometry"] != nil,
        @"v4 encoding must be exactly v3 plus hit_test, preserving all three hit fields without coercion");
    HasHit(node, YES);
}
static NSArray<NSDictionary *> *BadShapes(void)
{
    NSMutableArray *cases = [NSMutableArray array];
    for(NSDictionary *test in @[
        @{@"name": @"null", @"value": NSNull.null}, @{@"name": @"array", @"value": @[]},
        @{@"name": @"string", @"value": @"uikit_hit_test"}, @{@"name": @"number", @"value": @1},
        @{@"name": @"boolean", @"value": @YES}, @{@"name": @"empty", @"value": @{} }]) [cases addObject:test];
    for(NSString *key in @[@"basis", @"point", @"reachable"])
    {
        NSMutableDictionary *hit = [Hit(NO) mutableCopy]; [hit removeObjectForKey:key];
        [cases addObject:@{@"name": [@"missing_" stringByAppendingString:key], @"value": hit}];
    }
    NSMutableDictionary *extra = [Hit(NO) mutableCopy]; extra[@"trusted"] = @YES;
    [cases addObject:@{@"name": @"extra_key", @"value": extra}];
    for(id basis in @[@"geometry", @"UIKit_hit_test", @"uikit_hit_test ", @"", @YES, @1, @[], NSNull.null])
    {
        NSMutableDictionary *hit = [Hit(NO) mutableCopy]; hit[@"basis"] = basis;
        [cases addObject:@{@"name": [@"basis_" stringByAppendingString:[basis description]], @"value": hit}];
    }
    for(id reachable in @[@0, @1, @0.0, @1.0, @"false", @"true", NSNull.null, @[], @{}])
        [cases addObject:@{@"name": [@"reachable_" stringByAppendingString:[reachable description]], @"value": HitAt(@[@60, @150], reachable)}];
    return cases;
}
static NSArray<NSDictionary *> *BadPoints(void)
{
    NSMutableArray *cases = [NSMutableArray array];
    for(id point in @[NSNull.null, @{}, @"60,150", @60, @[], @[@60], @[@60, @150, @0]])
        [cases addObject:@{@"name": [@"point_shape_" stringByAppendingString:[point description]], @"value": HitAt(point, @NO)}];
    NSArray *bad = @[@YES, @NO, @"60", @"150", NSNull.null, @[], @{}, @(NAN), @(INFINITY), @(-INFINITY),
        @(DBL_MAX), @(-DBL_MAX), @((double)(NSIntegerMax / 16) + 4096.0), @(-((double)(NSIntegerMax / 16) + 4096.0))];
    for(NSUInteger axis = 0; axis < 2; axis++) for(NSUInteger i = 0; i < bad.count; i++)
    {
        NSMutableArray *point = [@[@60.0, @150.0] mutableCopy]; point[axis] = bad[i];
        [cases addObject:@{@"name": [NSString stringWithFormat:@"axis_%lu_bad_%lu", (unsigned long)axis, (unsigned long)i], @"value": HitAt(point, @NO)}];
    }
    return cases;
}
// Geometry components can each be legal while their intersection center is
// outside the same numeric bound. This isolates point-bound validation from
// center validation; merely supplying a huge mismatched point cannot do that.
static NSDictionary *LimitGeometry(BOOL beyond)
{
    double limit = (double)(NSIntegerMax / 16), left = beyond ? limit : limit - 2048.0;
    return @{@"frame": @[@(left), @100.0, @4096.0, @100.0], @"clip": @[@(left), @0.0, @4096.0, @844.0]};
}
static NSArray *LimitRect(BOOL beyond)
{
    double limit = (double)(NSIntegerMax / 16);
    return @[@((NSInteger)(beyond ? limit : limit - 2048.0)), @100, @4096, @100];
}
static NSDictionary *LimitHit(BOOL beyond)
{
    double limit = (double)(NSIntegerMax / 16);
    return HitAt(@[@(beyond ? limit + 2048.0 : limit), @150.0], @YES);
}
static NSData *Filled(PGElementRect r)
{
    NSMutableData *gray = [NSMutableData dataWithLength:390 * 844]; uint8_t *bytes = gray.mutableBytes;
    memset(bytes, 255, gray.length);
    for(NSInteger y = r.top; y < r.top + r.height; y++) for(NSInteger x = r.left; x < r.left + r.width; x++) bytes[y * 390 + x] = 60;
    return gray;
}
static PGElementNode *VisualText(id hit)
{
    NSDictionary *geometry = @{@"frame": @[@40, @100, @180, @44], @"clip": @[@0, @0, @390, @844]};
    return Parsed(Changed(Item(@"custom.control", @"Continue", @[@40, @100, @180, @44], geometry, hit),
        @{@"type": @"StaticText", @"clickable": @NO, @"interactive": @NO}));
}

NSArray<NSDictionary *> *PGHitTestEvidenceScenarios(void)
{
    NSMutableArray *results = [NSMutableArray array];
    void (^scenario)(NSString *, void (^)(NSMutableDictionary *)) = ^(NSString *name, void (^body)(NSMutableDictionary *)) {
        PGResetTestTransport(); NSMutableDictionary *evidence = [NSMutableDictionary dictionary];
        @try { body(evidence); [results addObject:@{@"name": [@"hit_test_evidence_" stringByAppendingString:name], @"passed": @YES, @"observed": evidence}]; }
        @catch(NSException *exception) { [results addObject:@{@"name": [@"hit_test_evidence_" stringByAppendingString:name], @"passed": @NO,
            @"reason": exception.reason ?: exception.name, @"observed": evidence}]; }
    };
    // 01-08: policy -> Player -> receipt -> device boundary. Getter assertions
    // cannot mask a baseline's real, unwanted action attempt.
    scenario(@"blocked_click_resolve_yes", ^(NSMutableDictionary *e) {
        PGElementNode *node = Node(Hit(NO)); StandardLive(node);
        Blocked(Run([PGOperate clickOnNode:node], @[node], YES, Policy(), e), @"source_point_blocked"); HasHit(node, YES);
    });
    scenario(@"blocked_click_resolve_no", ^(NSMutableDictionary *e) {
        PGElementNode *node = Node(Hit(NO)); StandardLive(node);
        Blocked(Run([PGOperate clickOnNode:node], @[node], NO, Policy(), e), @"source_point_blocked");
    });
    scenario(@"blocked_query_id_before_resolution_or_snapshot", ^(NSMutableDictionary *e) {
        NSMutableArray *rows = [NSMutableArray array];
        for(NSString *act in @[@"CLICK", @"CLICK_ID"]) for(NSNumber *resolve in @[@YES, @NO])
            [rows addObject:@{@"name": [NSString stringWithFormat:@"%@_%@", act, resolve], @"act": act, @"resolve": resolve}];
        Matrix(e, rows, ^(NSDictionary *f, NSMutableDictionary *one) {
            PGElementNode *node = Node(Hit(NO)); StandardLive(node);
            PGOperate *operate = Query(node, f[@"act"], YES, NO); operate.rect = (PGElementRect){250, 500, 20, 20};
            Blocked(Run(operate, @[node], [f[@"resolve"] boolValue], Policy(), one), @"source_point_blocked");
        });
    });
    scenario(@"blocked_query_text_before_resolution_or_snapshot", ^(NSMutableDictionary *e) {
        NSMutableArray *rows = [NSMutableArray array];
        for(NSString *act in @[@"CLICK", @"CLICK_TEXT"]) for(NSNumber *resolve in @[@YES, @NO])
            [rows addObject:@{@"name": [NSString stringWithFormat:@"%@_%@", act, resolve], @"act": act, @"resolve": resolve}];
        Matrix(e, rows, ^(NSDictionary *f, NSMutableDictionary *one) {
            PGElementNode *node = Node(Hit(NO)); StandardLive(node);
            PGOperate *operate = Query(node, f[@"act"], NO, YES); operate.rect = (PGElementRect){0, 0, 0, 0};
            Blocked(Run(operate, @[node], [f[@"resolve"] boolValue], Policy(), one), @"source_point_blocked");
        });
    });
    scenario(@"blocked_full_query_conjunction_ignores_stale_rect", ^(NSMutableDictionary *e) {
        Matrix(e, @[@{@"name": @"resolve_yes", @"resolve": @YES}, @{@"name": @"resolve_no", @"resolve": @NO}], ^(NSDictionary *f, NSMutableDictionary *one) {
            PGElementNode *node = Node(Hit(NO)); StandardLive(node); PGOperate *operate = Query(node, @"CLICK", YES, YES);
            operate.rect = (PGElementRect){200, 600, 1, 1}; PGExecutionPolicy *policy = Policy();
            one[@"policy_denial"] = [policy denialForOperate:operate nodes:@[node] foreground:YES resolveElement:[f[@"resolve"] boolValue]] ?: NSNull.null;
            Blocked(Run(operate, @[node], [f[@"resolve"] boolValue], policy, one), @"source_point_blocked");
            Check([one[@"policy_denial"] isEqual:@"source_point_blocked"], @"public execution policy must own known-blocked denial");
        });
    });
    scenario(@"blocked_bare_click_one_point_exact", ^(NSMutableDictionary *e) {
        Matrix(e, @[@{@"name": @"resolve_yes", @"resolve": @YES}, @{@"name": @"resolve_no", @"resolve": @NO}], ^(NSDictionary *f, NSMutableDictionary *one) {
            PGElementNode *node = Node(Hit(NO)); StandardLive(node);
            Blocked(Run(Bare(60, 150), @[node], [f[@"resolve"] boolValue], Policy(), one), @"source_point_blocked");
        });
    });
    scenario(@"blocked_long_press_double_tap_and_type_zero_attempts", ^(NSMutableDictionary *e) {
        NSMutableArray *rows = [NSMutableArray array];
        for(NSString *act in @[@"LONG_PRESS", @"DOUBLE_TAP", @"TYPE"]) for(NSNumber *resolve in @[@YES, @NO])
            [rows addObject:@{@"name": [NSString stringWithFormat:@"%@_%@", act, resolve], @"act": act, @"resolve": resolve}];
        Matrix(e, rows, ^(NSDictionary *f, NSMutableDictionary *one) {
            PGElementNode *node = Node(Hit(NO)); StandardLive(node); PGOperate *operate = [PGOperate clickOnNode:node];
            operate.act = f[@"act"]; operate.text = @"sample input";
            Blocked(Run(operate, @[node], [f[@"resolve"] boolValue], Policy(), one), @"source_point_blocked");
        });
    });
    scenario(@"nested_blocked_does_not_poison_reachable_sibling", ^(NSMutableDictionary *e) {
        NSMutableDictionary *root = [Item(@"container", @"Container", @[@0, @0, @390, @844], nil, nil) mutableCopy];
        root[@"children"] = @[Item(@"covered", @"Covered", @[@40, @100, @40, @100], Geometry(), Hit(NO)),
            Item(@"open", @"Open", @[@40, @100, @40, @100], Geometry(), Hit(YES))];
        NSArray *nodes = [PGElementNode nodesFromResult:@[root]]; PGElementNode *parent = nodes.firstObject;
        Check(parent.children.count == 2, @"semantic tree must retain known-blocked nodes");
        PGElementNode *covered = parent.children[0], *open = parent.children[1]; StandardLive(covered);
        NSMutableDictionary *denied = [NSMutableDictionary dictionary]; e[@"blocked"] = denied;
        Blocked(Run(Query(covered, @"CLICK", YES, YES), nodes, YES, Policy(), denied), @"source_point_blocked");
        PGResetTestTransport(); StandardLive(open);
        NSDictionary *run = Run(Query(open, @"CLICK", YES, YES), nodes, YES, Policy(), e); Success(run, @[@60, @150], 1); Binding(run, @"verified", @"target", 2);
    });
    // 09: direct CLASS entry point must reject before any query, for every
    // currently supported type family, even when a perfect live target exists.
    scenario(@"direct_binding_all_supported_classes_block_before_query", ^(NSMutableDictionary *e) {
        NSArray *types = @[
            @{@"name": @"Button", @"type": @(XCUIElementTypeButton)}, @{@"name": @"Link", @"type": @(XCUIElementTypeLink)},
            @{@"name": @"MenuItem", @"type": @(XCUIElementTypeMenuItem)}, @{@"name": @"ToolbarButton", @"type": @(XCUIElementTypeToolbarButton)},
            @{@"name": @"Icon", @"type": @(XCUIElementTypeIcon)}, @{@"name": @"Image", @"type": @(XCUIElementTypeImage)},
            @{@"name": @"StaticText", @"type": @(XCUIElementTypeStaticText)}, @{@"name": @"UILabel", @"type": @(XCUIElementTypeStaticText)},
            @{@"name": @"Cell", @"type": @(XCUIElementTypeCell)}, @{@"name": @"Switch", @"type": @(XCUIElementTypeSwitch)},
            @{@"name": @"Slider", @"type": @(XCUIElementTypeSlider)}, @{@"name": @"TextField", @"type": @(XCUIElementTypeTextField)},
            @{@"name": @"SecureTextField", @"type": @(XCUIElementTypeSecureTextField)}, @{@"name": @"SearchField", @"type": @(XCUIElementTypeSearchField)},
            @{@"name": @"TextView", @"type": @(XCUIElementTypeTextView)}, @{@"name": @"CollectionView", @"type": @(XCUIElementTypeCollectionView)},
            @{@"name": @"TableView", @"type": @(XCUIElementTypeTable)}, @{@"name": @"ScrollView", @"type": @(XCUIElementTypeScrollView)}];
        Matrix(e, types, ^(NSDictionary *f, NSMutableDictionary *one) {
            PGElementNode *node = Parsed(Changed(Item(@"target", @"Open", @[@40, @100, @40, @100], Geometry(), Hit(NO)), @{@"type": f[@"name"]}));
            PGTestElements = @[Live(node, CGRectMake(40, 100, 200, 100), [f[@"type"] integerValue])];
            PGTargetBinding *binding = [PGTargetBinding bindNode:node inApplication:Application(XCUIApplicationStateRunningForeground)];
            one[@"reason"] = binding.reason; one[@"candidate_count"] = @(binding.candidateCount);
            one[@"queries"] = @(PGTestQueryCount); one[@"snapshots"] = @(PGTestElementSnapshotCount); one[@"taps"] = @(PGTestTapCount);
            Check([PGTargetBinding supportsNode:node] && binding.element == nil && [binding.reason isEqual:@"source_point_blocked"] &&
                binding.candidateCount == 0 && PGTestQueryCount == 0 && PGTestElementSnapshotCount == 0 && PGTestMatchingIdentifierCount == 0 &&
                PGTestHittableReadCount == 0 && PGTestTapCount == 0, @"direct class binding may not query or bind a source-known blocked point");
        });
    });
    scenario(@"query_requires_all_id_text_and_type_constraints", ^(NSMutableDictionary *e) {
        Matrix(e, @[@{@"name": @"different_id"}, @{@"name": @"different_text"}, @{@"name": @"different_type"}], ^(NSDictionary *f, NSMutableDictionary *one) {
            PGElementNode *blocked = Node(Hit(NO)); NSMutableDictionary *changes = [NSMutableDictionary dictionary];
            XCUIElementType type = XCUIElementTypeButton;
            if([f[@"name"] isEqual:@"different_id"]) changes[@"identifier"] = @"other";
            if([f[@"name"] isEqual:@"different_text"]) changes[@"label"] = @"Other details";
            if([f[@"name"] isEqual:@"different_type"]) { changes[@"type"] = @"Link"; type = XCUIElementTypeLink; }
            PGElementNode *allowed = Parsed(Changed(Item(@"primary", @"Open details", @[@40, @100, @40, @100], Geometry(), Hit(YES)), changes));
            PGTestElements = @[Live(allowed, CGRectMake(40, 100, 200, 100), type)];
            PGOperate *operate = Query(allowed, @"CLICK", YES, YES); PGExecutionPolicy *policy = Policy();
            one[@"policy_denial"] = [policy denialForOperate:operate nodes:@[blocked, allowed] foreground:YES resolveElement:YES] ?: NSNull.null;
            NSDictionary *run = Run(operate, @[blocked, allowed], YES, policy, one); Success(run, @[@60, @150], 1); Binding(run, @"verified", @"target", 2);
            Check(one[@"policy_denial"] == NSNull.null, @"one matching query field or same rectangle cannot override another mismatched query field");
        });
    });
    scenario(@"bare_other_coordinates_inside_rect_are_not_blocked", ^(NSMutableDictionary *e) {
        NSMutableArray *rows = [NSMutableArray array];
        for(NSArray *point in @[@[@59, @150], @[@60, @149], @[@41, @101], @[@79, @199]]) for(NSNumber *resolve in @[@YES, @NO])
            [rows addObject:@{@"name": [NSString stringWithFormat:@"%@_%@", point, resolve], @"point": point, @"resolve": resolve}];
        Matrix(e, rows, ^(NSDictionary *f, NSMutableDictionary *one) {
            PGElementNode *node = Node(Hit(NO)); NSArray *point = f[@"point"];
            PGOperate *operate = Bare([point[0] integerValue], [point[1] integerValue]);
            Success(Run(operate, @[node], [f[@"resolve"] boolValue], Policy(), one), point, 0);
        });
        NSMutableDictionary *nearby = [NSMutableDictionary dictionary]; e[@"nearby_observation_point"] = nearby;
        Matrix(nearby, @[@{@"name": @"resolve_yes", @"resolve": @YES}, @{@"name": @"resolve_no", @"resolve": @NO}], ^(NSDictionary *f, NSMutableDictionary *one) {
            // The declaration is within the center tolerance, but the bare
            // point is not equal to that observed double. Do not expand a
            // single blocked observation into a neighborhood of coordinates.
            PGElementNode *node = Node(HitAt(@[@60.0000002, @150.0], @NO));
            Success(Run(Bare(60, 150), @[node], [f[@"resolve"] boolValue], Policy(), one), @[@60, @150], 0);
        });
        // A same-rect action of another type also lacks a matching source.
        PGResetTestTransport(); PGElementNode *node = Node(Hit(NO)); PGOperate *otherType = [PGOperate clickOnNode:node]; otherType.name = @"Link";
        NSString *denial = [Policy() denialForOperate:otherType nodes:@[node] foreground:YES resolveElement:NO];
        e[@"other_type_denial"] = denial ?: NSNull.null; Check(denial == nil, @"rect matching also requires matching type");
    });
    scenario(@"positive_fractional_clip_uses_fresh_transport_center", ^(NSMutableDictionary *e) {
        NSDictionary *geometry = @{@"frame": @[@40.25, @100.75, @200.5, @100.5], @"clip": @[@0.0, @0.0, @100.75, @844.0]};
        NSDictionary *hit = HitAt(@[@70.5, @151.0], @YES);
        PGElementNode *node = Parsed(Item(@"fractional", @"Open", @[@40, @101, @61, @101], geometry, hit));
        PGTestElements = @[Live(node, CGRectMake(48.25, 104.75, 200.5, 100.5), XCUIElementTypeButton)];
        NSDictionary *run = Run([PGOperate clickOnNode:node], @[node], YES, Policy(), e);
        Success(run, @[@74.5, @155.0], 1); Binding(run, @"verified", @"target", 2); EncodedHit(node, hit, e);
    });
    scenario(@"unknown_geometry_and_legacy_are_not_visibility_proof", ^(NSMutableDictionary *e) {
        Matrix(e, @[@{@"name": @"geometry_only", @"geometry": @YES}, @{@"name": @"legacy_no_geometry", @"geometry": @NO}], ^(NSDictionary *f, NSMutableDictionary *one) {
            BOOL geometric = [f[@"geometry"] boolValue];
            PGElementNode *node = Parsed(Item(@"unknown", @"Open", geometric ? @[@40, @100, @40, @100] : @[@40, @100, @200, @100], geometric ? Geometry() : nil, nil));
            StandardLive(node); NSDictionary *run = Run([PGOperate clickOnNode:node], @[node], YES, Policy(), one);
            Success(run, geometric ? @[@60, @150] : @[@140, @150], 1); Binding(run, @"verified", @"unknown", 2); HasHit(node, NO);
            NSDictionary *frame = [PGObservationTrace frameForScreen:Screen(@[node])]; one[@"encoded"] = frame;
            NSDictionary *wire = [frame[@"nodes"] firstObject];
            Check([wire[@"nodeVersion"] isEqual:(geometric ? @3 : @2)] && wire[@"hit_test"] == nil, @"unknown nodes must retain their old wire version without invented hit evidence");
        });
    });
    scenario(@"positive_and_unknown_preserve_full_frame_iou_boundary", ^(NSMutableDictionary *e) {
        NSMutableArray *rows = [NSMutableArray array];
        for(NSNumber *known in @[@YES, @NO]) for(NSNumber *delta in @[@12, @13])
            [rows addObject:@{@"name": [NSString stringWithFormat:@"known_%@_dy_%@", known, delta], @"known": known, @"delta": delta}];
        Matrix(e, rows, ^(NSDictionary *f, NSMutableDictionary *one) {
            BOOL known = [f[@"known"] boolValue]; NSInteger delta = [f[@"delta"] integerValue];
            NSDictionary *geometry = @{@"frame": @[@40, @100, @120, @68], @"clip": @[@0, @0, @80, @844]};
            PGElementNode *node = Parsed(Item(@"iou", @"Open", @[@40, @100, @40, @68], geometry, known ? HitAt(@[@60, @134], @YES) : nil));
            PGTestElements = @[Live(node, CGRectMake(40, 100 + delta, 120, 68), XCUIElementTypeButton)];
            NSDictionary *run = Run([PGOperate clickOnNode:node], @[node], YES, Policy(), one);
            // dy=12 gives 56/80 == .7; dy=13 is strictly below .7.
            if(delta == 12) Success(run, @[@60, @146], 1); else NoInjection(run, PGOperateResultTargetNotFound);
            Binding(run, delta == 12 ? @"verified" : @"geometry_changed", known ? @"target" : @"unknown", delta == 12 ? 2 : 1);
        });
    });
    scenario(@"positive_unknown_keep_identity_disabled_and_uniqueness", ^(NSMutableDictionary *e) {
        NSMutableArray *rows = [NSMutableArray array];
        for(NSNumber *known in @[@YES, @NO]) for(NSString *kind in @[@"identity_changed", @"disabled", @"ambiguous_target", @"snapshot_unavailable", @"target_missing"])
            [rows addObject:@{@"name": [NSString stringWithFormat:@"%@_%@", known, kind], @"known": known, @"kind": kind}];
        Matrix(e, rows, ^(NSDictionary *f, NSMutableDictionary *one) {
            PGElementNode *node = Node([f[@"known"] boolValue] ? Hit(YES) : nil); StandardLive(node);
            NSString *kind = f[@"kind"]; XCUIElement *live = PGTestElements.firstObject;
            if([kind isEqual:@"identity_changed"]) live.label = @"Changed label";
            if([kind isEqual:@"disabled"]) live.enabled = NO;
            if([kind isEqual:@"ambiguous_target"]) PGTestElements = @[live, Live(node, CGRectMake(41, 100, 200, 100), XCUIElementTypeButton)];
            if([kind isEqual:@"snapshot_unavailable"]) PGTestElementSnapshotFailures = 1;
            if([kind isEqual:@"target_missing"]) PGTestElements = @[];
            NSDictionary *run = Run([PGOperate clickOnNode:node], @[node], YES, Policy(), one); NoInjection(run, PGOperateResultTargetNotFound);
            // A changed label is excluded by the full identity query before snapshots.
            BOOL excluded = [kind isEqual:@"target_missing"] || [kind isEqual:@"identity_changed"];
            Binding(run, excluded ? @"target_missing" : kind, [f[@"known"] boolValue] ? @"target" : @"unknown",
                excluded ? 0 : ([kind isEqual:@"ambiguous_target"] ? 2 : 1));
        });
    });
    scenario(@"positive_hit_never_grants_protected_scene_permission", ^(NSMutableDictionary *e) {
        NSMutableArray *rows = [NSMutableArray array];
        for(NSString *scene in @[@"ad", @"paywall", @"system_alert", @"outside", @"image_preview", @"form"])
            [rows addObject:@{@"name": scene}];
        Matrix(e, rows, ^(NSDictionary *f, NSMutableDictionary *one) {
            PGElementNode *node = Node(Hit(YES)); StandardLive(node); PGExecutionPolicy *policy = Policy(); [policy holdForScene:f[@"name"]];
            Blocked(Run([PGOperate clickOnNode:node], @[node], YES, policy, one), @"protected_scene");
        });
    });
    scenario(@"dedicated_close_permit_still_denies_known_blocked", ^(NSMutableDictionary *e) {
        Matrix(e, @[@{@"name": @"blocked", @"hit": Hit(NO)}, @{@"name": @"positive", @"hit": Hit(YES)}, @{@"name": @"unknown", @"hit": NSNull.null}], ^(NSDictionary *f, NSMutableDictionary *one) {
            id hit = f[@"hit"] == NSNull.null ? nil : f[@"hit"];
            PGElementNode *node = Parsed(Item(@"close", @"Close", @[@40, @100, @40, @100], Geometry(), hit));
            PGOperate *close = [PGOperate clickOnNode:node]; PGExecutionPolicy *policy = Policy(); [policy authorizeCoverDismissal:close];
            NSDictionary *run = Run(close, @[node], NO, policy, one);
            if([f[@"name"] isEqual:@"blocked"]) Blocked(run, @"source_point_blocked");
            else
            {
                Success(run, nil, 0); NSArray *point = [run[@"points"] firstObject];
                Check([point[0] doubleValue] >= 40 && [point[0] doubleValue] < 80 && [point[1] doubleValue] >= 100 && [point[1] doubleValue] < 200,
                    @"authorized close must retain the dedicated coordinate path");
            }
        });
    });
    scenario(@"positive_unknown_preserve_foreground_destructive_restart", ^(NSMutableDictionary *e) {
        NSMutableArray *rows = [NSMutableArray array];
        for(NSNumber *known in @[@YES, @NO]) for(NSString *kind in @[@"target_not_foreground", @"destructive_target", @"restart_disabled"])
            [rows addObject:@{@"name": [NSString stringWithFormat:@"%@_%@", known, kind], @"known": known, @"kind": kind}];
        Matrix(e, rows, ^(NSDictionary *f, NSMutableDictionary *one) {
            PGElementNode *node = Node([f[@"known"] boolValue] ? Hit(YES) : nil); StandardLive(node);
            NSString *kind = f[@"kind"]; if([kind isEqual:@"destructive_target"]) node.label = @"Delete account";
            PGOperate *operate = [kind isEqual:@"restart_disabled"] ? [PGOperate restart] : [PGOperate clickOnNode:node];
            XCUIApplicationState state = [kind isEqual:@"target_not_foreground"] ? XCUIApplicationStateRunningBackground : XCUIApplicationStateRunningForeground;
            Blocked(RunState(operate, @[node], YES, Policy(), state, one), kind);
        });
    });
    scenario(@"filters_keep_semantic_tree_and_exclude_known_blocked", ^(NSMutableDictionary *e) {
        NSMutableArray *rows = [NSMutableArray array];
        for(NSString *state in @[@"blocked", @"positive", @"unknown"]) for(NSNumber *enabled in @[@YES, @NO])
            [rows addObject:@{@"name": [NSString stringWithFormat:@"%@_%@", state, enabled], @"state": state, @"enabled": enabled}];
        Matrix(e, rows, ^(NSDictionary *f, NSMutableDictionary *one) {
            BOOL blocked = [f[@"state"] isEqual:@"blocked"], enabled = [f[@"enabled"] boolValue];
            PGElementNode *node = Node([f[@"state"] isEqual:@"unknown"] ? nil : Hit(!blocked)); node.enabled = f[@"enabled"];
            NSMutableDictionary *actual = [NSMutableDictionary dictionary]; one[@"filters"] = actual;
            for(NSNumber *kind in @[@(PGActionFilterAll), @(PGActionFilterValid), @(PGActionFilterSceneEvidence), @(PGActionFilterEnabled), @(PGActionFilterUnvisited)])
                actual[kind.stringValue] = @([PGActionFilter includeNode:node kind:kind.integerValue visits:0]);
            Check([actual[@(PGActionFilterAll).stringValue] boolValue] && [actual[@(PGActionFilterValid).stringValue] boolValue] &&
                [actual[@(PGActionFilterSceneEvidence).stringValue] boolValue], @"blocked/disabled evidence must not erase semantic scene nodes");
            Check([actual[@(PGActionFilterEnabled).stringValue] boolValue] == (!blocked && enabled) &&
                [actual[@(PGActionFilterUnvisited).stringValue] boolValue] == (!blocked && enabled) &&
                ![PGActionFilter includeNode:node kind:PGActionFilterUnvisited visits:1], @"execution filters must intersect enabled, unvisited and known-blocked evidence");
            Check(![PGActionFilter includeNode:node kind:PGActionFilterEnabled visits:0 target:@"different-target"], @"target constraint must remain active");
            for(NSString *label in @[@"Subscribe $4.99", @"Delete account"])
            {
                node.label = label; Check(![PGActionFilter includeNode:node kind:PGActionFilterEnabled visits:0], @"positive hit evidence cannot make purchase/destructive controls selectable");
            }
        });
    });
    scenario(@"visual_fill_cannot_promote_known_blocked_text", ^(NSMutableDictionary *e) {
        PGElementNode *node = VisualText(HitAt(@[@130, @122], @NO)); NSUInteger promoted = 99;
        NSArray *nodes = [PGVisualControlEvidence nodes:@[node] gray:Filled(node.rect) width:390 height:844 screenSize:CGSizeMake(390, 844) promoted:&promoted];
        PGElementNode *result = nodes.firstObject; e[@"promoted"] = @(promoted); e[@"clickable"] = @(result.clickable); e[@"interactive"] = @(result.interactive);
        // Execute before promotion/getter assertions, so old behavior records
        // an actual unsafe injection instead of merely failing a new property.
        PGTestElements = @[Live(result, CGRectMake(40, 100, 180, 44), XCUIElementTypeStaticText)];
        Blocked(Run([PGOperate clickOnNode:result], nodes, YES, Policy(), e), @"source_point_blocked");
        Check(nodes.count == 1 && promoted == 0 && !result.clickable && !result.interactive, @"flat pixel fill cannot turn a blocked StaticText into a control"); HasHit(result, YES);
    });
    scenario(@"visual_clone_preserves_hit_geometry_and_identity", ^(NSMutableDictionary *e) {
        Matrix(e, @[@{@"name": @"positive", @"known": @YES}, @{@"name": @"unknown", @"known": @NO}], ^(NSDictionary *f, NSMutableDictionary *one) {
            BOOL known = [f[@"known"] boolValue]; NSDictionary *hit = HitAt(@[@130, @122], @YES);
            PGElementNode *node = VisualText(known ? hit : nil); PGElementNode *child = Node(nil); node.children = @[child];
            NSUInteger promoted = 0; NSArray *nodes = [PGVisualControlEvidence nodes:@[node] gray:Filled(node.rect) width:390 height:844 screenSize:CGSizeMake(390, 844) promoted:&promoted];
            PGElementNode *clone = nodes.firstObject; one[@"promoted"] = @(promoted);
            PGTestElements = @[Live(clone, CGRectMake(40, 100, 180, 44), XCUIElementTypeStaticText)];
            NSDictionary *run = Run([PGOperate clickOnNode:clone], nodes, YES, Policy(), one); Success(run, @[@130, @122], 1); Binding(run, @"verified", known ? @"target" : @"unknown", 2);
            Check(promoted == 1 && clone != node && clone.clickable && clone.interactive && !node.clickable && !node.interactive &&
                clone.geometry == node.geometry && [PGHitRectValues(clone.rect) isEqual:PGHitRectValues(node.rect)] && clone.children.firstObject == child &&
                [clone.type isEqual:node.type] && [clone.path isEqual:node.path] && [clone.identifier isEqual:node.identifier] &&
                [clone.label isEqual:node.label] && clone.enabled == node.enabled, @"visual promotion must clone without losing provenance or changing source identity");
            HasHit(clone, known); Check(HitObject(clone) == HitObject(node), @"clone must retain the same immutable hit evidence"); if(known) EncodedHit(clone, hit, one);
        });
    });
    scenario(@"json_valid_double_center_and_true_false_are_retained", ^(NSMutableDictionary *e) {
        NSMutableArray *rows = [NSMutableArray array];
        for(NSNumber *reachable in @[@YES, @NO]) for(NSNumber *offset in @[@0.0, @0.0000002])
            [rows addObject:@{@"name": [NSString stringWithFormat:@"%@_%@", reachable, offset], @"reachable": reachable, @"offset": offset}];
        Matrix(e, rows, ^(NSDictionary *f, NSMutableDictionary *one) {
            NSDictionary *geometry = @{@"frame": @[@40.125, @100.25, @200.5, @100.5], @"clip": @[@0.0, @0.0, @100.625, @844.0]};
            NSDictionary *hit = HitAt(@[@(70.375 + [f[@"offset"] doubleValue]), @150.5], f[@"reachable"]);
            PGElementNode *node = Parsed(Item(@"double", @"Open", @[@40, @100, @61, @101], geometry, hit));
            EncodedHit(node, hit, one);
        });
        PGElementNode *atLimit = Parsed(Item(@"limit", @"Limit", LimitRect(NO), LimitGeometry(NO), LimitHit(NO)));
        NSMutableDictionary *limitEvidence = [NSMutableDictionary dictionary]; e[@"inclusive_numeric_limit"] = limitEvidence;
        EncodedHit(atLimit, LimitHit(NO), limitEvidence);
        // No declaration keeps the original lenient source-JSON conversion.
        PGElementNode *legacy = Parsed(Changed(Item(@"legacy", @"Legacy", @[@1, @100, @40, @20], nil, nil),
            @{@"rect": @{@"left": @"1junk", @"top": @100.75, @"width": @40, @"height": @20}}));
        Check([PGHitRectValues(legacy.rect) isEqual:@[@1, @100, @40, @20]], @"no hit declaration must retain legacy source parsing"); HasHit(legacy, NO);
    });
    scenario(@"json_invalid_shape_basis_and_non_cfboolean_prune", ^(NSMutableDictionary *e) {
        Matrix(e, BadShapes(), ^(NSDictionary *f, NSMutableDictionary *one) { Pruned(Item(@"invalid", @"Invalid", @[@40, @100, @40, @100], Geometry(), f[@"value"]), one); });
    });
    scenario(@"json_invalid_point_types_finiteness_and_bound_prune", ^(NSMutableDictionary *e) {
        Matrix(e, BadPoints(), ^(NSDictionary *f, NSMutableDictionary *one) { Pruned(Item(@"invalid", @"Invalid", @[@40, @100, @40, @100], Geometry(), f[@"value"]), one); });
    });
    scenario(@"json_center_or_geometry_violation_never_falls_back", ^(NSMutableDictionary *e) {
        NSMutableArray *rows = [NSMutableArray array];
        for(NSArray *point in @[@[@60.000002, @150], @[@60, @150.000002], @[@140, @150], @[@40, @100], @[@80, @200]])
            [rows addObject:@{@"name": [@"wrong_center_" stringByAppendingString:[point description]], @"item": Item(@"invalid", @"Invalid", @[@40, @100, @40, @100], Geometry(), HitAt(point, @NO))}];
        [rows addObject:@{@"name": @"geometry_missing", @"item": Item(@"invalid", @"Invalid", @[@40, @100, @40, @100], nil, Hit(NO))}];
        for(id geometry in @[NSNull.null, @{}, @[], @{@"frame": @[@40, @100, @200, @100]},
            @{@"frame": @[@YES, @100, @200, @100], @"clip": @[@0, @0, @80, @844]},
            @{@"frame": @[@40, @100, @200, @100], @"clip": @[@300, @0, @80, @844]}])
            [rows addObject:@{@"name": [@"invalid_geometry_" stringByAppendingString:[geometry description]], @"item": Item(@"invalid", @"Invalid", @[@40, @100, @40, @100], geometry, Hit(NO))}];
        for(id rect in @[NSNull.null, @{}, @{@"left": @40.5, @"top": @100, @"width": @40, @"height": @100},
            @{@"left": @YES, @"top": @100, @"width": @40, @"height": @100},
            @{@"left": @40, @"top": @100, @"width": @41, @"height": @100}])
            [rows addObject:@{@"name": [@"invalid_rect_" stringByAppendingString:[rect description]], @"item": Changed(Item(@"invalid", @"Invalid", @[@40, @100, @40, @100], Geometry(), Hit(NO)), @{@"rect": rect})}];
        // An empty intersection is valid geometry for some legacy parents,
        // but has no observation center at which hit_test can be declared.
        NSDictionary *empty = @{@"frame": @[@40, @100, @0, @0], @"clip": @[@0, @0, @390, @844]};
        [rows addObject:@{@"name": @"empty_intersection", @"item": Item(@"invalid", @"Invalid", @[@0, @0, @0, @0], empty, HitAt(@[@40, @100], @NO))}];
        [rows addObject:@{@"name": @"center_exceeds_geometry_numeric_limit", @"item": Item(@"invalid", @"Invalid", LimitRect(YES), LimitGeometry(YES), LimitHit(YES))}];
        Matrix(e, rows, ^(NSDictionary *f, NSMutableDictionary *one) { Pruned(f[@"item"], one); });
    });
    scenario(@"json_bad_child_prunes_only_its_subtree_not_parent", ^(NSMutableDictionary *e) {
        NSMutableDictionary *bad = [Item(@"bad", @"Bad", @[@40, @100, @40, @100], Geometry(), HitAt(@[@61, @150], @YES)) mutableCopy];
        bad[@"children"] = @[Item(@"bad.child", @"Child", @[@40, @100, @40, @100], Geometry(), Hit(YES))];
        NSMutableDictionary *parent = [Item(@"parent", @"Parent", @[@0, @0, @390, @844], nil, nil) mutableCopy];
        parent[@"children"] = @[Item(@"before", @"Before", @[@40, @100, @40, @100], Geometry(), nil), bad,
            Item(@"after", @"After", @[@40, @100, @40, @100], Geometry(), Hit(YES))];
        NSArray *nodes = [PGElementNode nodesFromResult:@[parent]]; e[@"identifiers"] = Identifiers(nodes);
        Check([Identifiers(nodes) isEqual:@[@"parent", @"before", @"after"]], @"bad nested declaration must preserve parent and siblings without promoting its descendants");
        PGElementNode *parsedParent = nodes.firstObject;
        PGElementNode *after = parsedParent.children.lastObject; StandardLive(after);
        NSDictionary *run = Run(Query(after, @"CLICK", YES, YES), nodes, YES, Policy(), e); Success(run, @[@60, @150], 1); Binding(run, @"verified", @"target", 2);
    });
    scenario(@"handwritten_v4_blocked_replay_skips_without_query", ^(NSMutableDictionary *e) {
        NSDictionary *frame = WireFrame(@[Wire4(NO)]); e[@"wire_input"] = frame;
        PGStepScreen *screen = Decode(frame, e); PGElementNode *node = screen.nodes.firstObject; StandardLive(node);
        Blocked(Run([PGOperate clickOnNode:node], screen.nodes, YES, Policy(), e), @"source_point_blocked");
        EncodedHit(node, Hit(NO), e);
    });
    scenario(@"handwritten_v4_positive_replay_reaches_real_transport", ^(NSMutableDictionary *e) {
        NSMutableDictionary *wire = Wire4(YES); wire[@"geometry"] = @{@"frame": @[@40.25, @100.75, @200.5, @100.5], @"clip": @[@0.0, @0.0, @100.75, @844.0]};
        wire[@"rect"] = @[@40, @101, @61, @101]; wire[@"hit_test"] = HitAt(@[@70.5, @151], @YES);
        NSDictionary *frame = WireFrame(@[wire]); e[@"wire_input"] = frame; PGStepScreen *screen = Decode(frame, e);
        PGElementNode *node = screen.nodes.firstObject; PGTestElements = @[Live(node, CGRectMake(48.25, 104.75, 200.5, 100.5), XCUIElementTypeButton)];
        NSDictionary *run = Run([PGOperate clickOnNode:node], screen.nodes, YES, Policy(), e); Success(run, @[@74.5, @155], 1); Binding(run, @"verified", @"target", 2);
        Check([[PGObservationTrace frameForScreen:screen] isEqual:frame], @"handwritten fractional v4 must re-encode losslessly");
    });
    scenario(@"mixed_v1_to_v4_nested_and_pixel_wire_lossless", ^(NSMutableDictionary *e) {
        NSMutableDictionary *v1 = Wire(1), *v2 = Wire(2), *v3 = Wire(3), *v4 = Wire4(YES);
        v1[@"children"] = @[v2]; v2[@"children"] = @[v3]; v3[@"children"] = @[v4];
        v2[@"enabled"] = NSNull.null; v3[@"enabled"] = @NO;
        NSMutableDictionary *frame = WireFrame(@[v1]); frame[@"pixelNodes"] = @[Wire(1), Wire(2), Wire(3), Wire4(NO)];
        PGStepScreen *screen = Decode(frame, e); NSDictionary *encoded = [PGObservationTrace frameForScreen:screen]; e[@"encoded_frame"] = encoded;
        Check([encoded isEqual:frame], @"mixed v1-v4 node versions, nullable enabled, children and pixel nodes must survive exactly");
        NSArray *flat = [PGElementNode flattenedNodes:screen.nodes];
        for(NSUInteger i = 0; i < 3; i++) HasHit(flat[i], NO); HasHit(flat[3], YES);
        // Execute independently decoded legacy versions as well as v4. Legacy
        // v1/v2 compare their original rect; v3/v4 compare full source frames.
        NSMutableArray *rows = [NSMutableArray array];
        for(NSNumber *version in @[@1, @2, @3, @4]) [rows addObject:@{@"name": version.stringValue, @"version": version}];
        Matrix(e, rows, ^(NSDictionary *f, NSMutableDictionary *one) {
            NSInteger version = [f[@"version"] integerValue];
            PGStepScreen *decoded = Decode(WireFrame(@[version == 4 ? Wire4(YES) : Wire(version)]), one); PGElementNode *node = decoded.nodes.firstObject;
            PGTestElements = @[Live(node, version < 3 ? CGRectMake(40, 100, 40, 100) : CGRectMake(40, 100, 200, 100), XCUIElementTypeButton)];
            NSDictionary *run = Run([PGOperate clickOnNode:node], decoded.nodes, YES, Policy(), one); Success(run, @[@60, @150], 1); Binding(run, @"verified", version == 4 ? @"target" : @"unknown", 2);
        });
    });
    scenario(@"trace_exact_v4_keys_future5_and_legacy_smuggling", ^(NSMutableDictionary *e) {
        NSMutableArray *rows = [NSMutableArray array];
        for(NSString *key in Wire4(NO))
        {
            NSMutableDictionary *wire = Wire4(NO); [wire removeObjectForKey:key];
            [rows addObject:@{@"name": [@"v4_missing_" stringByAppendingString:key], @"wire": wire}];
        }
        for(NSString *key in @[@"hitTest", @"trusted", @"visibility"])
        {
            NSMutableDictionary *wire = Wire4(NO); wire[key] = @YES;
            [rows addObject:@{@"name": [@"v4_extra_" stringByAppendingString:key], @"wire": wire}];
        }
        for(id version in @[@5, @4.5, @YES, @"4", NSNull.null])
        {
            NSMutableDictionary *wire = Wire4(NO); wire[@"nodeVersion"] = version;
            [rows addObject:@{@"name": [@"invalid_version_" stringByAppendingString:[version description]], @"wire": wire}];
        }
        for(NSNumber *version in @[@1, @2, @3])
        {
            NSMutableDictionary *wire = Wire(version.integerValue); wire[@"hit_test"] = Hit(YES);
            [rows addObject:@{@"name": [NSString stringWithFormat:@"v%@_hit_smuggling", version], @"wire": wire}];
            if(version.integerValue < 3)
            {
                wire = Wire(version.integerValue); wire[@"geometry"] = Geometry();
                [rows addObject:@{@"name": [NSString stringWithFormat:@"v%@_geometry_smuggling", version], @"wire": wire}];
            }
        }
        NSMutableDictionary *future = Wire(3); future[@"nodeVersion"] = @5;
        [rows addObject:@{@"name": @"future5_without_hit", @"wire": future}];
        Matrix(e, rows, ^(NSDictionary *f, NSMutableDictionary *one) { RejectWire(WireFrame(@[f[@"wire"]]), one); });
    });
    scenario(@"trace_invalid_hit_geometry_nested_or_pixels_reject_frame", ^(NSMutableDictionary *e) {
        NSMutableArray *hits = [NSMutableArray arrayWithArray:BadShapes()]; [hits addObjectsFromArray:BadPoints()];
        [hits addObject:@{@"name": @"wrong_center_x", @"value": HitAt(@[@60.000002, @150], @YES)}];
        [hits addObject:@{@"name": @"wrong_center_y", @"value": HitAt(@[@60, @150.000002], @NO)}];
        NSMutableArray *rows = [NSMutableArray array];
        for(NSDictionary *f in hits)
        {
            NSMutableDictionary *wire = Wire4(NO); wire[@"hit_test"] = f[@"value"];
            [rows addObject:@{@"name": f[@"name"], @"frame": WireFrame(@[Wire(1), wire, Wire(2)])}];
        }
        NSMutableDictionary *overLimit = Wire4(YES); overLimit[@"geometry"] = LimitGeometry(YES);
        overLimit[@"rect"] = LimitRect(YES); overLimit[@"hit_test"] = LimitHit(YES);
        [rows addObject:@{@"name": @"center_exceeds_geometry_numeric_limit", @"frame": WireFrame(@[overLimit])}];
        for(NSString *placement in @[@"root", @"child", @"pixel"])
            for(NSString *kind in @[@"no_geometry", @"null_geometry", @"rect_mismatch", @"missing_enabled", @"numeric_enabled"])
        {
            NSMutableDictionary *bad = Wire4(NO);
            if([kind isEqual:@"no_geometry"]) [bad removeObjectForKey:@"geometry"];
            if([kind isEqual:@"null_geometry"]) bad[@"geometry"] = NSNull.null;
            if([kind isEqual:@"rect_mismatch"]) bad[@"rect"] = @[@40, @100, @41, @100];
            if([kind isEqual:@"missing_enabled"]) [bad removeObjectForKey:@"enabled"];
            if([kind isEqual:@"numeric_enabled"]) bad[@"enabled"] = @1;
            NSMutableDictionary *frame = WireFrame(@[Wire(1)]);
            if([placement isEqual:@"root"]) frame[@"nodes"] = @[Wire(1), bad];
            if([placement isEqual:@"child"]) { NSMutableDictionary *parent = Wire(2); parent[@"children"] = @[bad]; frame[@"nodes"] = @[parent]; }
            if([placement isEqual:@"pixel"]) frame[@"pixelNodes"] = @[bad];
            [rows addObject:@{@"name": [NSString stringWithFormat:@"%@_%@", placement, kind], @"frame": frame}];
        }
        Matrix(e, rows, ^(NSDictionary *f, NSMutableDictionary *one) { RejectWire(f[@"frame"], one); });
    });
    scenario(@"encoder_cannot_launder_hit_without_valid_geometry", ^(NSMutableDictionary *e) {
        Matrix(e, @[@{@"name": @"geometry_removed"}, @{@"name": @"rect_changed"}], ^(NSDictionary *f, NSMutableDictionary *one) {
            PGElementNode *node = Node(Hit(NO));
            if([f[@"name"] isEqual:@"geometry_removed"]) node.geometry = nil; else node.rect = (PGElementRect){40, 100, 41, 100};
            NSDictionary *frame = [PGObservationTrace frameForScreen:Screen(@[node])]; one[@"encoded_frame"] = frame;
            Check(PGHitIsBoolean(frame[@"complete"]) && ![frame[@"complete"] boolValue], @"encoder must fail closed rather than drop hit_test and downgrade an invalid evidenced node");
        });
        PGResetTestTransport(); PGElementNode *node = Node(Hit(NO));
        NSDictionary *frame = [PGObservationTrace frameForScreen:Screen(@[node])]; e[@"blocked_roundtrip"] = frame;
        PGStepScreen *decoded = Decode(frame, e); PGElementNode *replayed = decoded.nodes.firstObject; StandardLive(replayed);
        Blocked(Run([PGOperate clickOnNode:replayed], decoded.nodes, NO, Policy(), e), @"source_point_blocked"); EncodedHit(replayed, Hit(NO), e);
    });
    scenario(@"shared_fixture_targets_pass_semantic_safety_and_player", ^(NSMutableDictionary *e) {
        NSArray<NSDictionary *> *targets = PGHitFixtureTargets();
        e[@"fixture_targets"] = targets;
        Check(targets.count == 4, @"shared UIKit fixture must provide exactly four ordered targets");
        NSMutableArray<NSDictionary *> *rows = [NSMutableArray array];
        for(NSUInteger index = 0; index < targets.count; index++)
        {
            NSMutableDictionary *row = [targets[index] mutableCopy];
            row[@"name"] = row[@"identifier"] ?: @""; row[@"fixture_index"] = @(index); [rows addObject:row];
        }
        Matrix(e, rows, ^(NSDictionary *f, NSMutableDictionary *one) {
            NSString *identifier = f[@"identifier"], *label = f[@"label"]; id reachable = f[@"reachable"];
            Check([identifier isKindOfClass:NSString.class] && identifier.length > 0 &&
                [label isKindOfClass:NSString.class] && label.length > 0 && PGHitIsBoolean(reachable),
                @"shared target must provide an identifier, label and CFBoolean reachable");
            one[@"fixture_index"] = f[@"fixture_index"];
            one[@"identifier"] = identifier; one[@"label"] = label; one[@"expected_reachable"] = reachable;
            PGElementNode *node = Parsed(Item(identifier, label, @[@40, @100, @40, @100], Geometry(), Hit([reachable boolValue])));
            BOOL sceneEvidence = [PGActionFilter includeNode:node kind:PGActionFilterSceneEvidence visits:0];
            BOOL enabled = [PGActionFilter includeNode:node kind:PGActionFilterEnabled visits:0];
            one[@"scene_evidence"] = @(sceneEvidence); one[@"enabled"] = @(enabled);
            StandardLive(node);
            // Always record the real execution before checking the filters.
            // A conflicting fixture phrase must expose production's denial,
            // receipt=false and zero transport attempts in the red evidence.
            NSDictionary *run = Run(Query(node, @"CLICK", YES, YES), @[node], YES, Policy(), one);
            Check(sceneEvidence, @"shared fixture target must remain SceneEvidence; identifier/label must not conflict with existing semantic safety rules");
            Check(enabled == [reachable boolValue], @"shared fixture Enabled must equal its expected point reachability");
            if([reachable boolValue])
            {
                Success(run, @[@60, @150], 1); Binding(run, @"verified", @"target", 2);
            }
            else Blocked(run, @"source_point_blocked");
        });
    });
    return results;
}
