#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import "PGOverlayGate.h"
#import "PGCommandPlayer.h"
#import "PGBlockRecovery.h"
#import "PGActionFilter.h"
#import "PGOperatePlayer.h"
#import "PGActionTiming.h"
#import "PGXCTestIdleBudget.h"
#import "PGClickCorrector.h"
#import "PGFormRecovery.h"
#import "PGTargetReadiness.h"
#import "target_readiness_scenarios.h"
#import "action_outcome_scenarios.h"
#import "PGExplorationFeedback.h"
#import "PGModel.h"
#import "PGReuseModel.h"
#import "PGVisualAttemptGuard.h"
#import "PGElementExclusion.h"
#import "PGReviewPrompt.h"
#import "PGStartupGate.h"
#import "PGImageGate.h"
#import "PGOutsideGate.h"
#import "PGSystemPicker.h"
#import "PGAppWatch.h"
#import "PGAppRestart.h"
#import "visual_control_scenarios.h"
#import "alert_choice_scenarios.h"
#import "recovery_probe_scenarios.h"
#import "anonymous_recovery_scenarios.h"
#import "verification_feedback_scenarios.h"
#import "input_readiness_scenarios.h"
#import "clipped_geometry_scenarios.h"
#import "hit_test_evidence_scenarios.h"
#import "source_diagnostics_scenarios.h"
#import "visibility_evidence_scenarios.h"
#import "source_integrity_scenarios.h"
#if __has_include("external_outcome_scenarios.h")
#import "external_outcome_scenarios.h"
#endif
#if __has_include("execution_receipt_scenarios.h")
#import "execution_receipt_scenarios.h"
#endif
#if __has_include("external_feedback_scenarios.h")
#import "external_feedback_scenarios.h"
#endif
#if __has_include("injection_boundary_scenarios.h")
#import "injection_boundary_scenarios.h"
#endif

// UIKit's NSValue spelling, used by the shared command converter.
@implementation NSValue (PGHostCGPoint)
+ (NSValue *)valueWithCGPoint:(CGPoint)point
{
    return [NSValue valueWithBytes:&point objCType:@encode(CGPoint)];
}
- (CGPoint)CGPointValue
{
    CGPoint point;
    [self getValue:&point size:sizeof(point)];
    return point;
}
@end

@interface PGClockCorrector : PGClickCorrector
@end
@implementation PGClockCorrector
- (PGActionTiming *)correctionTiming
{
    return [[PGActionTiming alloc] initWithClock:^NSTimeInterval { return PGTestUptime; }];
}
@end

// The real player runs with a deterministic clock and a fake device transport.
// Nothing in its query, execution, result or logging policy is overridden.
@interface PGClockOperatePlayer : PGOperatePlayer
@end
static double PGIdleFixtureTimeout=60;
static NSUInteger PGIdleFixtureWrites=0;
static double PGIdleFixtureGet(void) {return PGIdleFixtureTimeout;}
static int PGIdleFixtureSet(double value) {PGIdleFixtureWrites++;PGIdleFixtureTimeout=value;return 0;}
@implementation PGClockOperatePlayer
+ (PGXCTestIdleBudget *)idleBudget
{
    return [[PGXCTestIdleBudget alloc] initWithGetter:PGIdleFixtureGet setter:PGIdleFixtureSet];
}
+ (PGActionTiming *)actionTiming
{
    return [[PGActionTiming alloc] initWithClock:^NSTimeInterval { return PGTestUptime; }];
}
@end

// Only the device-observation boundary is replaced. All classification,
// decisions, filtering, recovery and gesture conversion below are production .m files.
@implementation PGStepSnapshot
@end
static NSArray<PGElementNode *> *PGHostStepSnapshotNodes;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wincomplete-implementation"
#ifdef PGSTEP_PRODUCER_IMPLEMENTATION
#include PGSTEP_PRODUCER_IMPLEMENTATION
#else
@implementation PGStepScreen
- (NSArray<PGElementNode *> *)explorationNodes { return self.nodes; }
- (void)discardTreeCache {} // This harness has no acquisition cache.
- (PGStepSnapshot *)snapshotInApplication:(XCUIApplication *)application
{
    PGStepSnapshot *snapshot = [PGStepSnapshot new];
    snapshot.nodes = PGHostStepSnapshotNodes ?: self.nodes;
    snapshot.elapsedMillis = PGTestQueryMillis;
    snapshot.failure = PGTestSnapshotFailure;
    PGTestUptime += PGTestQueryMillis / 1000.0;
    return snapshot;
}
@end
#endif
#pragma clang diagnostic pop

static void Require(BOOL condition, NSString *message)
{
    if(!condition) @throw [NSException exceptionWithName:@"ScenarioFailure" reason:message userInfo:nil];
}

static PGElementNode *Node(NSString *type, NSString *identifier, NSString *label, PGElementRect rect)
{
    PGElementNode *node = [PGElementNode new];
    node.type = type;
    node.identifier = identifier;
    node.label = label;
    node.value = @"";
    node.rect = rect;
    node.visible = YES;
    node.interactive = YES;
    node.clickable = YES;
    node.children = @[];
    return node;
}

static NSArray<PGElementNode *> *Form(NSString *identifier, BOOL secure)
{
    NSMutableArray *nodes = [NSMutableArray arrayWithObject:Node(secure ? @"SecureTextField" : @"TextField", identifier, @"", (PGElementRect){40, 150, 250, 40})];
    for(NSInteger index = 0; index < 4; index++)
        [nodes addObject:Node(@"Cell", [NSString stringWithFormat:@"key.%ld", (long)index], @[@"A", @"B", @"C", @"D"][index], (PGElementRect){20 + index * 80, 350, 60, 45})];
    return nodes;
}

static PGOverlayDecision *DecideAtActivity(PGOverlayGate *gate, NSArray *nodes, uint64_t fingerprint, NSString *activity)
{
    PGStepScreen *screen = [PGStepScreen new];
    screen.nodes = nodes;
    screen.screenSize = CGSizeMake(390, 844);
    screen.pixelSize = screen.screenSize;
    screen.usePoints = YES;
    screen.fingerprint = fingerprint;
    screen.activity = activity;
    return [gate decisionForScreen:screen application:(id)[NSObject new]];
}

static PGOverlayDecision *Decide(PGOverlayGate *gate, NSArray *nodes, uint64_t fingerprint)
{
    return DecideAtActivity(gate, nodes, fingerprint, @"Example.Form");
}

static NSDictionary *TraceWithPolicy(PGOperate *operate, NSArray *nodes, BOOL resolve, PGExecutionPolicy *policy)
{
    XCUIApplication *application = [XCUIApplication new];
    application.state = XCUIApplicationStateRunningForeground;
    XCUIElement *keyboard = [XCUIElement new];
    keyboard.exists = PGTestKeyboardPresent;
    application.keyboards = [XCUIElementQuery new];
    application.keyboards.allElementsBoundByIndex = @[keyboard];
    NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    PGEventLog *log = [[PGEventLog alloc] initWithDirectory:directory];
    PGCaseSchedule *cases = [[PGCaseSchedule alloc] initWithCases:@[@{@"timeout": @120}]];
    PGOperateResult result = [PGClockOperatePlayer traceOperate:operate nodes:nodes inApp:application cases:cases log:log timeoutMillis:8000 resolveElement:resolve screen:CGSizeMake(390, 844) policy:policy];
    [log finish];
    NSString *lines = [NSString stringWithContentsOfFile:log.filePath encoding:NSUTF8StringEncoding error:NULL];
    NSMutableArray *events = [NSMutableArray array];
    for(NSString *line in [lines componentsSeparatedByString:@"\n"])
    {
        if(line.length == 0) continue;
        [events addObject:[NSJSONSerialization JSONObjectWithData:[line dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL]];
    }
    NSDictionary *trace = @{@"result": @(result), @"events": events, @"failures": @(cases.failCount), @"anomalies": [log.anomalies fields], @"summary": [log.anomalies line]};
    if(operate.restartID.length > 0) NSLog(@"whitebox_restart %@", [log.anomalies line]);
    [[NSFileManager defaultManager] removeItemAtPath:directory error:NULL];
    return trace;
}

static NSDictionary *Trace(PGOperate *operate, NSArray *nodes, BOOL resolve)
{
    return TraceWithPolicy(operate, nodes, resolve, [[PGExecutionPolicy alloc] initWithAllowsRestart:YES]);
}

static NSDictionary *Event(NSDictionary *trace, NSString *kind)
{
    for(NSDictionary *event in trace[@"events"])
        if([event[@"event_type"] isEqual:kind]) return event;
    return @{};
}

// A query can match old attributes before the final snapshot changes. This is
// transport data only; the real PGOperatePlayer/PGElementQuery make decisions.
#import "binding_transport_fixtures.h"
@implementation PGBindingSnapshotElement
- (id<XCUIElementSnapshot>)snapshotWithError:(NSError **)error
{
    self.snapshotReads++;
    id<XCUIElementSnapshot> snapshot = [super snapshotWithError:error];
    if(self.snapshotHook) self.snapshotHook();
    return snapshot ? (self.attributesSnapshot ?: snapshot) : nil;
}
@end

static XCUIElement *BindingElement(XCUIElementType type, NSString *identifier, NSString *label, CGRect frame)
{
    XCUIElement *element = [XCUIElement new];
    element.elementType = type; element.identifier = identifier; element.label = label;
    element.frame = frame; element.exists = YES;
    return element;
}

static NSDictionary *BindingAttributes(XCUIElement *element)
{
    CGRect frame = element.frame;
    NSMutableDictionary *attributes = [@{@"type": @(element.elementType), @"identifier": element.identifier ?: @"",
             @"label": element.label ?: @"", @"value": element.value ?: @"",
             @"enabled": @(element.enabled), @"exists": @(element.exists),
             @"frame": @[@(frame.origin.x), @(frame.origin.y), @(frame.size.width), @(frame.size.height)]} mutableCopy];
    if([element isKindOfClass:[PGBindingSnapshotElement class]])
        attributes[@"snapshot_reads"] = @(((PGBindingSnapshotElement *)element).snapshotReads);
    return attributes;
}

static NSMutableDictionary *PGBindingEvidence;
static NSDictionary *BindingSourceAttributes(PGElementNode *source)
{
    return @{@"type": source.type ?: @"", @"identifier": source.identifier ?: @"",
        @"label": source.label ?: @"", @"value": source.value ?: @"",
        @"rect": @[@(source.rect.left), @(source.rect.top), @(source.rect.width), @(source.rect.height)]};
}
static NSDictionary *BindingTraceWithNodes(PGOperate *operate, PGElementNode *source, NSArray<PGElementNode *> *nodes, BOOL resolve)
{
    NSMutableArray *live = [NSMutableArray array];
    for(XCUIElement *element in PGTestElements)
    {
        NSMutableDictionary *attributes = [BindingAttributes(element) mutableCopy];
        if([element isKindOfClass:[PGBindingSnapshotElement class]] && ((PGBindingSnapshotElement *)element).attributesSnapshot)
            attributes[@"final_snapshot"] = BindingAttributes(((PGBindingSnapshotElement *)element).attributesSnapshot);
        [live addObject:attributes];
    }
    NSMutableArray *sourceNodes = [NSMutableArray array];
    for(PGElementNode *node in [PGElementNode flattenedNodes:nodes]) [sourceNodes addObject:BindingSourceAttributes(node)];
    PGBindingEvidence = [@{@"source": BindingSourceAttributes(source), @"source_nodes": sourceNodes,
        @"operate": [operate dictionary], @"query_id": operate.queryIdentifier ?: @"",
        @"query_text": operate.queryText ?: @"", @"resolve_element": @(resolve), @"live": live,
        @"faults": @{@"query": @(PGTestQueryFailures), @"snapshot_error": @(PGTestElementSnapshotFailures),
            @"snapshot_exception": @(PGTestElementSnapshotExceptions), @"injection": @(PGTestInjectionFailures)}} mutableCopy];
    NSDictionary *trace = Trace(operate, nodes, resolve);
    PGBindingEvidence[@"trace"] = trace;
    NSMutableArray *after = [NSMutableArray array];
    for(XCUIElement *element in PGTestElements) [after addObject:BindingAttributes(element)];
    PGBindingEvidence[@"live_after"] = after;
    PGBindingEvidence[@"transport"] = @{@"injection_attempts": @(PGTestTapCount), @"points": PGTestInjectionPoints,
        @"query_count": @(PGTestQueryCount), @"snapshot_count": @(PGTestElementSnapshotCount),
        @"matching_identifier_count": @(PGTestMatchingIdentifierCount), @"long_identifier_queries": @(PGTestLongIdentifierCount),
        @"hittable_reads": @(PGTestHittableReadCount), @"text_calls": @(PGTestTextCount), @"typed_texts": PGTestTypedTexts};
    return trace;
}
static NSDictionary *BindingTrace(PGOperate *operate, PGElementNode *source, BOOL resolve)
{
    return BindingTraceWithNodes(operate, source, @[source], resolve);
}

static void BindingReject(NSDictionary *trace)
{
    Require(PGTestTapCount == 0 && PGTestTextCount == 0 && [trace[@"result"] integerValue] != PGOperateResultSuccess,
            @"unverified named target must stop before injection, including stale-coordinate fallback");
    Require(PGTestHittableReadCount == 0, @"attributes verification must never call isHittable");
}

static void BindingAccept(NSDictionary *trace, CGRect frame)
{
    Require([trace[@"result"] integerValue] == PGOperateResultSuccess && PGTestTapCount == 1,
            @"one verified target must execute exactly one gesture");
    NSArray *point = PGTestInjectionPoints.lastObject;
    Require(point.count == 2 && fabs([point[0] doubleValue] - CGRectGetMidX(frame)) < 0.001 &&
            fabs([point[1] doubleValue] - CGRectGetMidY(frame)) < 0.001 && PGTestElementSnapshotCount > 0,
            @"injection must use the final attributes snapshot center, not the old point");
    Require(PGTestHittableReadCount == 0 && PGTestLongIdentifierCount == 0,
            @"binding cannot use isHittable or an overlength matchingIdentifier query");
}

#include "identity_binding_scenarios.h"
#include "binding_query_scenarios.h"
#include "binding_budget_scenarios.h"
#include "paywall_exit_role_scenarios.h"
#include "paywall_fresh_exit_scenarios.h"
#include "paywall_navigation_scenarios.h"

static NSArray<NSDictionary *> *PGLiveTargetBindingScenarios(void)
{
    NSMutableArray *results = [NSMutableArray array];
    void (^scenario)(NSString *, void (^)(void)) = ^(NSString *name, void (^body)(void)) {
        PGResetTestTransport(); PGBindingEvidence = nil;
        NSMutableDictionary *result = [@{@"name": [@"target_binding_" stringByAppendingString:name]} mutableCopy];
        @try { body(); result[@"passed"] = @YES; }
        @catch(NSException *exception) { result[@"passed"] = @NO; result[@"reason"] = exception.reason ?: exception.name; }
        if(PGBindingEvidence) result[@"evidence"] = PGBindingEvidence;
        [results addObject:result];
    };
    PGElementRect bounds = {40, 100, 120, 60};
    CGRect frame = CGRectMake(40, 100, 120, 60);
    // Every semantic point action uses the same final binding contract.
    for(NSString *act in @[@"CLICK", @"LONG_PRESS", @"DOUBLE_TAP", @"TYPE"])
    {
        scenario([@"unchanged_" stringByAppendingString:act.lowercaseString], ^{
            PGElementNode *node = Node(@"Button", @"primary", @"打开A", bounds);
            PGOperate *operate = [PGOperate clickOnNode:node]; operate.act = act;
            if([act isEqual:@"TYPE"]) operate.text = @"input payload";
            PGTestElements = @[BindingElement(XCUIElementTypeButton, @"primary", @"打开A", frame)];
            BindingAccept(BindingTrace(operate, node, YES), frame);
            Require(PGTestTextCount == ([act isEqual:@"TYPE"] ? 1 : 0), @"only TYPE may enter text");
        });
        scenario([@"large_movement_rejected_" stringByAppendingString:act.lowercaseString], ^{
            PGElementNode *node = Node(@"Button", @"primary", @"打开A", bounds);
            PGOperate *operate = [PGOperate clickOnNode:node]; operate.act = act;
            PGTestElements = @[BindingElement(XCUIElementTypeButton, @"primary", @"打开A", CGRectMake(240, 400, 120, 60))];
            BindingReject(BindingTrace(operate, node, YES));
        });
        scenario([@"injection_exception_is_not_retried_" stringByAppendingString:act.lowercaseString], ^{
            PGElementNode *node = Node(@"Button", @"primary", @"打开A", bounds);
            PGOperate *operate = [PGOperate clickOnNode:node]; operate.act = act;
            PGTestInjectionFailures = 1;
            PGTestElements = @[BindingElement(XCUIElementTypeButton, @"primary", @"打开A", frame)];
            NSDictionary *trace = BindingTrace(operate, node, YES);
            Require(PGTestTapCount == 1 && PGTestTextCount == 0 && [trace[@"result"] integerValue] == PGOperateResultExecutionFailed &&
                [trace[@"failures"] integerValue] == 1, @"uncertain injection outcome must fail once without a second tap or text entry");
            Require(PGTestHittableReadCount == 0, @"injection does not need isHittable");
        });
    }
    scenario(@"small_movement_uses_fresh_center", ^{
        PGElementNode *node = Node(@"Button", @"primary", @"打开A", bounds);
        CGRect shifted = CGRectMake(50, 104, 120, 60);
        PGTestElements = @[BindingElement(XCUIElementTypeButton, @"primary", @"打开A", shifted)];
        BindingAccept(BindingTrace([PGOperate clickOnNode:node], node, YES), shifted);
    });
    scenario(@"moderate_geometry_recovery_uses_fresh_center", ^{
        PGElementNode *node = Node(@"Button", @"primary", @"打开A", bounds);
        CGRect shifted = CGRectMake(160, 160, 120, 60);
        PGTestElements = @[BindingElement(XCUIElementTypeButton, @"primary", @"打开A", shifted)];
        NSDictionary *trace = BindingTrace([PGOperate clickOnNode:node], node, YES);
        Require([trace[@"result"] integerValue] == PGOperateResultSuccess && PGTestTapCount == 1,
            @"a unique semantically identical control with a bounded layout move must remain explorable");
        NSDictionary *fallback = Event(trace, @"coordinate_fallback");
        Require([fallback[@"reason"] isEqual:@"fresh_geometry"] && [fallback[@"source"] isEqual:@"fresh_binding_frame"],
            @"bounded geometry recovery must expose a measurable fresh-frame fallback event");
        NSDictionary *binding = Event(trace, @"target_binding");
        Require([binding[@"coordinate_recovery_available"] boolValue] &&
            [binding[@"coordinate_recovery_reason"] isEqual:@"geometry_changed"],
            @"binding diagnostics must identify the bounded geometry recovery evidence");
        NSArray *point = PGTestInjectionPoints.lastObject;
        Require(point.count == 2 && fabs([point[0] doubleValue] - CGRectGetMidX(shifted)) < 0.001 &&
            fabs([point[1] doubleValue] - CGRectGetMidY(shifted)) < 0.001,
            @"bounded geometry recovery must use the fresh target center");
    });
    for(NSNumber *delta in @[@12, @13])
        scenario(delta.integerValue == 12 ? @"iou_exactly_point_seven_allowed" : @"iou_below_point_seven_rejected", ^{
            // dy=12 gives intersection 120*56 / union 120*80 = exactly 0.7.
            PGElementNode *node = Node(@"Button", @"primary", @"打开A", (PGElementRect){40, 100, 120, 68});
            CGRect shifted = CGRectMake(40, 100 + delta.integerValue, 120, 68);
            PGTestElements = @[BindingElement(XCUIElementTypeButton, @"primary", @"打开A", shifted)];
            NSDictionary *trace = BindingTrace([PGOperate clickOnNode:node], node, YES);
            if(delta.integerValue == 12) BindingAccept(trace, shifted); else BindingReject(trace);
        });
    for(NSString *change in @[@"label_reused", @"identifier_changed", @"identifier_case_changed", @"empty_label_becomes_named",
                              @"disabled", @"vanished", @"wrong_type", @"zero_frame", @"enlarged_frame", @"shrunken_frame"])
        scenario(change, ^{
            PGElementNode *node = Node(@"Button", @"primary", [change isEqual:@"empty_label_becomes_named"] ? @"" : @"打开A", bounds);
            XCUIElement *live = BindingElement(XCUIElementTypeButton, @"primary", node.label, frame);
            if([change isEqual:@"label_reused"] || [change isEqual:@"empty_label_becomes_named"]) live.label = @"打开B";
            if([change isEqual:@"identifier_changed"]) live.identifier = @"different";
            if([change isEqual:@"identifier_case_changed"]) live.identifier = @"PRIMARY";
            if([change isEqual:@"disabled"]) live.enabled = NO;
            if([change isEqual:@"vanished"]) live.exists = NO;
            if([change isEqual:@"wrong_type"]) live.elementType = XCUIElementTypeStaticText;
            if([change isEqual:@"zero_frame"]) live.frame = CGRectZero;
            if([change isEqual:@"enlarged_frame"]) live.frame = CGRectMake(40, 100, 240, 120);
            if([change isEqual:@"shrunken_frame"]) live.frame = CGRectMake(70, 115, 60, 30);
            PGTestElements = @[live];
            BindingReject(BindingTrace([PGOperate clickOnNode:node], node, YES));
        });
    for(NSString *fault in @[@"missing", @"query_exception", @"snapshot_error", @"snapshot_exception"])
        scenario(fault, ^{
            PGElementNode *node = Node(@"Button", @"primary", @"打开A", bounds);
            PGTestElements = [fault isEqual:@"missing"] ? @[] : @[BindingElement(XCUIElementTypeButton, @"primary", @"打开A", frame)];
            if([fault isEqual:@"query_exception"]) PGTestQueryFailures = 1;
            if([fault isEqual:@"snapshot_error"]) PGTestElementSnapshotFailures = 1;
            if([fault isEqual:@"snapshot_exception"]) PGTestElementSnapshotExceptions = 1;
            BindingReject(BindingTrace([PGOperate clickOnNode:node], node, YES));
        });
    for(NSString *label in @[@"打开A", @"打开A详情", @"opena"])
        scenario([@"label_only_" stringByAppendingString:label], ^{
            NSString *wanted = [label isEqual:@"opena"] ? @"OpenA" : @"打开A";
            PGElementNode *node = Node(@"Button", @"", wanted, bounds);
            PGTestElements = @[BindingElement(XCUIElementTypeButton, @"", label, frame)];
            NSDictionary *trace = BindingTrace([PGOperate clickOnNode:node], node, YES);
            if([label isEqual:wanted]) BindingAccept(trace, frame); else BindingReject(trace);
        });
    for(NSString *attribute in @[@"type", @"label", @"identifier", @"enabled"])
        scenario([@"final_snapshot_rechecks_" stringByAppendingString:attribute], ^{
            PGElementNode *node = Node(@"Button", @"primary", @"打开A", bounds);
            PGBindingSnapshotElement *live = [PGBindingSnapshotElement new];
            live.elementType = XCUIElementTypeButton; live.identifier = @"primary"; live.label = @"打开A"; live.exists = YES; live.frame = frame;
            XCUIElement *snapshot = BindingElement(XCUIElementTypeButton, @"primary", @"打开A", frame);
            if([attribute isEqual:@"type"]) snapshot.elementType = XCUIElementTypeStaticText;
            if([attribute isEqual:@"label"]) snapshot.label = @"打开B";
            if([attribute isEqual:@"identifier"]) snapshot.identifier = @"different";
            if([attribute isEqual:@"enabled"]) snapshot.enabled = NO;
            live.attributesSnapshot = snapshot; PGTestElements = @[live];
            BindingReject(BindingTrace([PGOperate clickOnNode:node], node, YES));
        });
    for(NSString *mode in @[@"unique_geometry", @"same_position", @"two_qualifying", @"different_label"])
        scenario([@"duplicate_id_" stringByAppendingString:mode], ^{
            PGElementNode *node = Node(@"Button", @"primary", @"打开A", bounds);
            XCUIElement *first = BindingElement(XCUIElementTypeButton, @"primary", @"打开A", frame);
            XCUIElement *second = BindingElement(XCUIElementTypeButton, @"primary", @"打开A", CGRectMake(40, 400, 120, 60));
            if([mode isEqual:@"same_position"] || [mode isEqual:@"different_label"]) second.frame = frame;
            if([mode isEqual:@"two_qualifying"]) second.frame = CGRectMake(45, 100, 120, 60);
            if([mode isEqual:@"different_label"]) { first.label = @"打开B"; second.label = @"打开A"; second.frame = CGRectMake(45, 100, 120, 60); }
            PGTestElements = @[first, second];
            NSDictionary *trace = BindingTrace([PGOperate clickOnNode:node], node, YES);
            if([mode isEqual:@"unique_geometry"]) BindingAccept(trace, frame);
            else if([mode isEqual:@"different_label"]) BindingAccept(trace, second.frame);
            else BindingReject(trace);
        });
    for(NSNumber *count in @[@24, @25])
        scenario(count.integerValue == 24 ? @"twenty_four_candidates_can_be_verified" : @"twenty_five_candidates_cannot_be_truncated", ^{
            PGElementNode *node = Node(@"Button", @"primary", @"打开A", bounds);
            NSMutableArray *elements = [NSMutableArray array];
            for(NSInteger index = 0; index < count.integerValue; index++)
                [elements addObject:BindingElement(XCUIElementTypeButton, @"primary", @"打开A",
                    index == 0 || index == 24 ? frame : CGRectMake(40, 400 + index * 70, 120, 60))];
            PGTestElements = elements;
            NSDictionary *trace = BindingTrace([PGOperate clickOnNode:node], node, YES);
            if(count.integerValue == 24) BindingAccept(trace, frame); else BindingReject(trace);
        });
    for(NSString *identifier in @[@"_0", @"_control", [@"long." stringByPaddingToLength:180 withString:@"x" startingAtIndex:0]])
        scenario(identifier.length > 128 ? @"long_literal_id_without_label" : [@"literal_identifier_" stringByAppendingString:identifier], ^{
            PGElementNode *node = Node(@"Button", identifier, @"", bounds);
            CGRect shifted = CGRectMake(50, 100, 120, 60);
            PGTestElements = @[BindingElement(XCUIElementTypeButton, @"decoy", @"", frame),
                               BindingElement(XCUIElementTypeButton, identifier, @"", shifted)];
            BindingAccept(BindingTrace([PGOperate clickOnNode:node], node, YES), shifted);
        });
    scenario(@"long_id_label_match_cannot_replace_exact_identity", ^{
        NSString *identifier = [@"long." stringByPaddingToLength:180 withString:@"x" startingAtIndex:0];
        PGElementNode *node = Node(@"Button", identifier, @"打开A", bounds);
        PGTestElements = @[BindingElement(XCUIElementTypeButton, @"different", @"打开A", frame)];
        BindingReject(BindingTrace([PGOperate clickOnNode:node], node, YES));
        Require(PGTestLongIdentifierCount == 0, @"long IDs must be checked through snapshot attributes");
    });
    for(NSString *mode in @[@"wrong_id_same_type_rect", @"duplicate_exact_identity", @"explicit_identity_missing",
                              @"wrong_label_same_id_rect", @"wrong_id_before_exact_source"])
        scenario([@"query_source_" stringByAppendingString:mode], ^{
            PGElementNode *target = Node(@"Button", @"primary", @"打开A", bounds);
            PGOperate *operate = [PGOperate clickOnNode:target];
            operate.queryIdentifier = @"primary"; operate.queryText = @"打开A";
            PGElementNode *other = Node(@"Button", @"different", @"打开A", bounds);
            NSArray *sources = @[other];
            CGRect shifted = CGRectMake(50, 100, 120, 60);
            XCUIElement *live = BindingElement(XCUIElementTypeButton, @"primary", @"打开A", shifted);
            PGTestElements = @[BindingElement(XCUIElementTypeButton, @"different", @"打开A", frame), live];
            if([mode isEqual:@"duplicate_exact_identity"])
                sources = @[target, Node(@"Button", @"primary", @"打开A", bounds)];
            if([mode isEqual:@"explicit_identity_missing"]) sources = @[];
            if([mode isEqual:@"wrong_label_same_id_rect"])
                sources = @[Node(@"Button", @"primary", @"打开B", bounds)];
            if([mode isEqual:@"wrong_id_before_exact_source"]) sources = @[other, target];
            NSDictionary *trace = BindingTraceWithNodes(operate, target, sources, YES);
            if([mode isEqual:@"wrong_id_before_exact_source"]) BindingAccept(trace, shifted);
            else BindingReject(trace);
        });
    for(NSString *label in @[@"", @"搜索内容"])
        scenario(label.length ? @"type_payload_is_not_the_field_label" : @"type_value_change_with_empty_label_is_allowed", ^{
            PGElementNode *node = Node(@"TextField", @"search", label, bounds); node.value = @"old value";
            PGOperate *operate = [PGOperate clickOnNode:node]; operate.act = @"TYPE"; operate.text = @"new input payload";
            XCUIElement *live = BindingElement(XCUIElementTypeTextField, @"search", label, CGRectMake(45, 100, 120, 60));
            live.value = @"changed value"; PGTestElements = @[live];
            BindingAccept(BindingTrace(operate, node, YES), live.frame);
            Require(PGTestTextCount == 1 && [PGTestTypedTexts isEqual:@[@"new input payload"]], @"text value and payload cannot become identity labels");
        });
    for(NSString *mode in @[@"unnamed_pixel", @"custom_type", @"coordinate_only"])
        scenario([@"outside_slice_" stringByAppendingString:mode], ^{
            BOOL custom = [mode isEqual:@"custom_type"], coordinate = [mode isEqual:@"coordinate_only"];
            PGElementNode *node = Node(custom ? @"CustomCanvasControl" : @"Image", custom || coordinate ? @"canvas" : @"", custom || coordinate ? @"打开A" : @"", bounds);
            NSDictionary *trace = BindingTrace([PGOperate clickOnNode:node], node, !coordinate);
            Require(PGTestTapCount == 1 && [trace[@"result"] integerValue] == PGOperateResultSuccess, @"existing unnamed/custom/coordinate strategy remains available outside named binding");
        });
    scenario(@"outside_slice_anonymous_exact_target", ^{
        PGElementNode *node = Node(@"Image", @"", @"", bounds);
        PGOperate *operate = [PGOperate clickOnNode:node]; operate.exactTarget = YES;
        NSDictionary *trace = BindingTrace(operate, node, YES);
        Require(PGTestTapCount == 1 && [trace[@"result"] integerValue] == PGOperateResultSuccess,
            @"exactTarget confirms anonymous local geometry; it must not invent a named binding requirement");
    });
    // Follow-up evidence starts from the already fixed runtime, rather than
    // pretending these newly discovered cases were in the original baseline.
    for(NSString *change in @[@"moved", @"disappeared", @"label_changed", @"disabled", @"type_changed", @"small_jitter"])
        scenario([@"followup_selected_changes_while_reading_later_candidate_" stringByAppendingString:change], ^{
            PGElementNode *node = Node(@"Button", @"primary", @"打开A", bounds);
            PGBindingSnapshotElement *selected = [PGBindingSnapshotElement new];
            selected.elementType = XCUIElementTypeButton; selected.identifier = @"primary"; selected.label = @"打开A";
            selected.exists = YES; selected.frame = frame;
            PGBindingSnapshotElement *later = [PGBindingSnapshotElement new];
            later.elementType = XCUIElementTypeButton; later.identifier = @"primary"; later.label = @"打开A";
            later.exists = YES; later.frame = CGRectMake(40, 400, 120, 60);
            __block BOOL mutated = NO;
            later.snapshotHook = ^{
                if(mutated) return;
                mutated = YES;
                if([change isEqual:@"moved"]) selected.frame = CGRectMake(240, 400, 120, 60);
                if([change isEqual:@"disappeared"]) selected.exists = NO;
                if([change isEqual:@"label_changed"]) selected.label = @"打开B";
                if([change isEqual:@"disabled"]) selected.enabled = NO;
                if([change isEqual:@"type_changed"]) selected.elementType = XCUIElementTypeStaticText;
                if([change isEqual:@"small_jitter"]) selected.frame = CGRectMake(45, 104, 120, 60);
            };
            PGTestElements = @[selected, later];
            NSDictionary *trace = BindingTrace([PGOperate clickOnNode:node], node, YES);
            PGBindingEvidence[@"mutation"] = change;
            Require(mutated && later.snapshotReads > 0, @"the later candidate must really change the selected element during enumeration");
            if([change isEqual:@"small_jitter"]) BindingAccept(trace, selected.frame); else BindingReject(trace);
            Require(selected.snapshotReads >= 2, @"selected attributes must be read again after the other candidates");
        });
    NSDictionary *nativeTypes = @{@"ToolbarButton": @(XCUIElementTypeToolbarButton),
        @"Link": @(XCUIElementTypeLink), @"MenuItem": @(XCUIElementTypeMenuItem)};
    for(NSString *type in @[@"ToolbarButton", @"Link", @"MenuItem"])
        for(NSString *state in @[@"normal", @"disappeared", @"type_replaced"])
            scenario([NSString stringWithFormat:@"followup_native_%@_%@", type, state], ^{
                PGElementNode *node = Node(type, @"native.control", @"打开A", bounds);
                XCUIElement *live = BindingElement([nativeTypes[type] integerValue], @"native.control", @"打开A", frame);
                if([state isEqual:@"type_replaced"]) live.elementType = XCUIElementTypeButton;
                PGTestElements = [state isEqual:@"disappeared"] ? @[] : @[live];
                NSDictionary *trace = BindingTrace([PGOperate clickOnNode:node], node, YES);
                if([state isEqual:@"normal"]) BindingAccept(trace, frame); else BindingReject(trace);
            });
    for(NSNumber *disappeared in @[@NO, @YES])
        scenario(disappeared.boolValue ? @"followup_anonymous_readiness_to_player_missing_source" : @"followup_anonymous_readiness_to_player_present", ^{
            PGElementNode *node = Node(@"Image", @"", @"", bounds);
            PGOperate *operate = [PGOperate clickOnNode:node]; PGTargetReadiness *ready = [PGTargetReadiness new];
            NSMutableArray *events = [NSMutableArray array];
            ready.eventHandler = ^(NSDictionary *event) { [events addObject:event]; };
            PGTargetReadinessStatus first = [ready prepareOperate:operate sourceNodes:@[node] observedNodes:@[node]
                activity:@"Example.Anonymous" readable:YES now:10];
            PGTargetReadinessStatus second = [ready prepareOperate:operate sourceNodes:@[node] observedNodes:@[node]
                activity:@"Example.Anonymous" readable:YES now:10.1];
            Require(first == PGTargetReadinessWait && second == PGTargetReadinessReady && operate.exactTarget &&
                operate.queryIdentifier.length == 0 && operate.queryText.length == 0, @"real readiness must confirm the anonymous plan without inventing a name");
            NSDictionary *trace = BindingTraceWithNodes(operate, node, disappeared.boolValue ? @[] : @[node], YES);
            PGBindingEvidence[@"readiness"] = @{@"statuses": @[@(first), @(second)], @"events": events, @"exact_target": @(operate.exactTarget)};
            if(disappeared.boolValue) BindingReject(trace);
            else Require(PGTestTapCount == 1 && [trace[@"result"] integerValue] == PGOperateResultSuccess,
                @"a present anonymous plan must execute through the real readiness-to-Player chain");
        });
    for(NSNumber *length in @[@128, @129])
        scenario([NSString stringWithFormat:@"followup_identifier_length_%@", length], ^{
            NSString *identifier = [@"id." stringByPaddingToLength:length.unsignedIntegerValue withString:@"x" startingAtIndex:0];
            PGElementNode *node = Node(@"Button", identifier, @"", bounds);
            CGRect shifted = CGRectMake(45, 100, 120, 60);
            PGTestElements = @[BindingElement(XCUIElementTypeButton, identifier, @"", shifted)];
            BindingAccept(BindingTrace([PGOperate clickOnNode:node], node, YES), shifted);
        });
    for(NSNumber *longID in @[@NO, @YES])
        scenario(longID.boolValue ? @"followup_long_identifier_and_long_label" : @"followup_long_label_only", ^{
            NSString *identifier = longID.boolValue ? [@"id." stringByPaddingToLength:129 withString:@"x" startingAtIndex:0] : @"";
            NSString *label = [@"Open " stringByPaddingToLength:400 withString:@"details " startingAtIndex:0];
            PGElementNode *node = Node(@"Button", identifier, label, bounds);
            PGTestElements = @[BindingElement(XCUIElementTypeButton, identifier, label, frame)];
            BindingAccept(BindingTrace([PGOperate clickOnNode:node], node, YES), frame);
        });
    for(NSNumber *count in @[@24, @25])
        scenario([NSString stringWithFormat:@"followup_long_id_empty_label_%@_type_candidates", count], ^{
            NSString *identifier = [@"id." stringByPaddingToLength:129 withString:@"x" startingAtIndex:0];
            PGElementNode *node = Node(@"Button", identifier, @"", bounds);
            NSMutableArray *elements = [NSMutableArray arrayWithObject:BindingElement(XCUIElementTypeButton, identifier, @"", frame)];
            for(NSInteger index = 1; index < count.integerValue; index++)
                [elements addObject:BindingElement(XCUIElementTypeButton, [NSString stringWithFormat:@"other.%ld", (long)index], @"", CGRectMake(40, 400 + index * 70, 120, 60))];
            PGTestElements = elements;
            NSDictionary *trace = BindingTrace([PGOperate clickOnNode:node], node, YES);
            if(count.integerValue == 24) BindingAccept(trace, frame); else BindingReject(trace);
            Require(PGTestLongIdentifierCount == 0, @"overlength IDs must not be sent to matchingIdentifier");
        });
    scenario(@"coordinate_recovery_known_snapshot_transport", ^{
        PGElementNode *node = Node(@"Button", @"", @"Open", bounds);
        PGErrorBindingFixture *live = BQElement(node, node.identifier, node.label);
        live.failAfterRead = 1;
        live.knownError = YES;
        PGTestElements = @[live];
        NSDictionary *trace = BindingTrace([PGOperate clickOnNode:node], node, YES);
        NSDictionary *fallback = Event(trace, @"coordinate_fallback");
        Require([trace[@"result"] integerValue] == PGOperateResultSuccess && PGTestTapCount == 1 &&
            [fallback[@"reason"] isEqual:@"known_snapshot_transport"],
            @"an ordinary point target may use one source-coordinate recovery after a bounded known snapshot transport miss");
        NSArray *point = PGTestInjectionPoints.lastObject;
        Require(point.count == 2 && fabs([point[0] doubleValue] - CGRectGetMidX(frame)) < 0.001 &&
            fabs([point[1] doubleValue] - CGRectGetMidY(frame)) < 0.001,
            @"coordinate recovery must use the admitted source center exactly once");
    });
    scenario(@"coordinate_recovery_never_bypasses_protection", ^{
        PGElementNode *node = Node(@"Button", @"", @"Open", bounds);
        PGErrorBindingFixture *live = BQElement(node, node.identifier, node.label);
        live.failAfterRead = 1; live.knownError = YES; PGTestElements = @[live];
        PGExecutionPolicy *policy = [[PGExecutionPolicy alloc] initWithAllowsRestart:YES];
        [policy holdForScene:@"paywall"];
        NSDictionary *trace = TraceWithPolicy([PGOperate clickOnNode:node], @[node], YES, policy);
        Require([trace[@"result"] integerValue] == PGOperateResultSkipped && PGTestTapCount == 0 &&
            [Event(trace, @"action_blocked")[@"reason"] isEqual:@"protected_scene"],
            @"coordinate recovery must never grant an ordinary action a protected-scene permit");
    });
    scenario(@"coordinate_recovery_never_bypasses_destructive_target", ^{
        PGElementNode *node = Node(@"Button", @"", @"Delete account", bounds);
        PGErrorBindingFixture *live = BQElement(node, node.identifier, node.label);
        live.failAfterRead = 1; live.knownError = YES; PGTestElements = @[live];
        NSDictionary *trace = BindingTrace([PGOperate clickOnNode:node], node, YES);
        Require([trace[@"result"] integerValue] == PGOperateResultSkipped && PGTestTapCount == 0 &&
            [Event(trace, @"action_blocked")[@"reason"] isEqual:@"destructive_target"],
            @"coordinate recovery must never bypass the destructive-action guard");
    });
    scenario(@"coordinate_recovery_requires_positive_source", ^{
        PGElementNode *node = Node(@"Button", @"", @"Open", bounds);
        node.visible = NO;
        PGErrorBindingFixture *live = BQElement(node, node.identifier, node.label);
        live.failAfterRead = 1; live.knownError = YES; PGTestElements = @[live];
        NSDictionary *trace = BindingTrace([PGOperate clickOnNode:node], node, YES);
        Require([trace[@"result"] integerValue] == PGOperateResultSkipped && PGTestTapCount == 0,
            @"coordinate recovery must not revive a source already marked invisible");
    });
    return results;
}

static NSDictionary *TraceCorrection(PGClockCorrector *corrector, PGOperate *operate, PGStepScreen *screen)
{
    NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    PGEventLog *log = [[PGEventLog alloc] initWithDirectory:directory];
    PGClickCorrection *correction = [corrector traceCorrectOperate:operate application:[XCUIApplication new] screen:screen pixelNodes:@[] pixelSize:CGSizeMake(390, 844) log:log];
    [log finish];
    NSString *lines = [NSString stringWithContentsOfFile:log.filePath encoding:NSUTF8StringEncoding error:NULL];
    NSMutableArray *events = [NSMutableArray array];
    for(NSString *line in [lines componentsSeparatedByString:@"\n"])
        if(line.length > 0) [events addObject:[NSJSONSerialization JSONObjectWithData:[line dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL]];
    [[NSFileManager defaultManager] removeItemAtPath:directory error:NULL];
    return @{@"correction": correction, @"events": events};
}

static PGFormRecovery *FormMachine(NSMutableArray *events)
{
    PGFormRecovery *form = [PGFormRecovery new];
    form.eventHandler = ^(NSDictionary *fields) { [events addObject:fields]; };
    return form;
}

static PGFormStep ObserveForm(PGFormRecovery *form, NSArray *nodes, BOOL recognized, BOOL readable)
{
    return [form observeNodes:nodes activity:@"Example.Form" recognized:recognized readable:readable hasEmptyEntry:YES hasClose:NO allowsRestart:YES];
}

static NSUInteger FormEvents(NSArray *events, NSString *phase)
{
    return [events filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"phase == %@", phase]].count;
}

static NSDictionary *ExecuteFormExit(BOOL injectionFailure)
{
    PGResetTestTransport(); PGTestInjectionFailures = injectionFailure ? 1 : 0;
    NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    PGEventLog *log = [[PGEventLog alloc] initWithDirectory:directory];
    PGOverlayGate *gate = [PGOverlayGate new]; gate.eventLog = log;
    NSArray *nodes = Form(@"answer", NO); ((PGElementNode *)nodes[0]).value = @"filled";
    PGOverlayDecision *exit = Decide(gate, nodes, 1);
    XCUIApplication *application = [XCUIApplication new]; application.state = XCUIApplicationStateRunningForeground;
    PGCaseSchedule *cases = [[PGCaseSchedule alloc] initWithCases:@[@{@"timeout": @120}]];
    PGOperateResult result = [PGClockOperatePlayer traceOperate:exit.operate nodes:nodes inApp:application cases:cases log:log timeoutMillis:8000 resolveElement:NO screen:CGSizeMake(390, 844) policy:[[PGExecutionPolicy alloc] initWithAllowsRestart:YES]];
    [gate noteDecision:exit succeeded:result == PGOperateResultSuccess];
    NSArray *home = @[Node(@"Button", @"home", @"Home", (PGElementRect){40, 150, 100, 40})];
    Decide(gate, home, 2); Decide(gate, home, 3);
    [log finish];
    NSDictionary *fields = [log.anomalies fields];
    NSLog(@"whitebox_form_%@ %@", injectionFailure ? @"failure" : @"success", [log.anomalies line]);
    [[NSFileManager defaultManager] removeItemAtPath:directory error:NULL];
    return @{@"result": @(result), @"metrics": fields[@"anomalies"], @"case_failures": @(cases.failCount)};
}

static PGStepScreen *ExcursionScreen(NSArray<PGElementNode *> *nodes, NSString *activity, uint64_t fingerprint)
{
    PGStepScreen *screen = [PGStepScreen new];
    screen.nodes = nodes; screen.activity = activity; screen.fingerprint = fingerprint;
    screen.usePoints = YES; screen.screenSize = CGSizeMake(390, 844); screen.pixelSize = screen.screenSize;
    return screen;
}

static PGStepScreen *ExcursionHome(void)
{
    return ExcursionScreen(@[
        Node(@"Button", @"preview.entry", @"Open preview", (PGElementRect){12, 80, 44, 44}),
        Node(@"Button", @"other.entry", @"Other destination", (PGElementRect){180, 240, 160, 44})], @"Example.Home", 101);
}

static PGStepScreen *ExcursionPreview(void)
{
    return ExcursionScreen(@[
        Node(@"Image", @"", @"", (PGElementRect){0, 286, 390, 300}),
        Node(@"Button", @"preview.close", @"Close", (PGElementRect){5, 40, 44, 44}),
        Node(@"StaticText", @"", @"3 / 20", (PGElementRect){170, 780, 70, 30}),
        Node(@"Button", @"", @"Share", (PGElementRect){330, 780, 44, 44})], @"Example.Preview", 202);
}

// A real model choice passes readiness twice. Only the actual player's result
// can create the origin; a ready-but-unexecuted plan uses the same path without it.
static PGOperate *PrepareExcursionEntry(PGExplorationFeedback *feedback, PGModel *model, PGStepScreen *home, BOOL execute)
{
    model.skipRestart = YES; model.selector.space = home.screenSize; model.selector.target = @"preview.entry";
    [feedback beginStep]; [feedback observeScreen:home];
    PGOperate *entry = [model operateForNodes:home.nodes activity:home.activity];
    model.selector.target = nil;
    Require([entry.text isEqual:@"Open preview"], @"fixture must choose the ordinary entry through the real selector");
    Require([feedback prepareOperate:entry screen:home] == PGTargetReadinessWait, @"first observation only prepares the entry");
    [feedback finishStep];
    [feedback beginStep]; [feedback observeScreen:home];
    Require(feedback.pendingOperate == entry && [feedback prepareOperate:entry screen:home] == PGTargetReadinessReady,
            @"the same entry must become ready before execution");
    if(execute)
    {
        // Explicit live transport for this fixture's ordinary home controls.
        // The real selector/readiness/player still decide identity and outcome.
        PGTestElements = @[
            BindingElement(XCUIElementTypeButton, @"preview.entry", @"Open preview", CGRectMake(12, 80, 44, 44)),
            BindingElement(XCUIElementTypeButton, @"other.entry", @"Other destination", CGRectMake(180, 240, 160, 44))];
        PGOperateResult result = [Trace(entry, home.nodes, YES)[@"result"] integerValue];
        [feedback noteExecution:entry result:result screen:home];
    }
    [feedback finishStep];
    return entry;
}

// Mirrors the runner's gate-only early continue/finally, including the empty
// first business hold. Protected nodes never enter observeScreen or the model.
static PGOverlayDecision *FeedbackImageStep(PGExplorationFeedback *feedback, PGImageGate *gate, PGStepScreen *screen)
{
    [feedback beginStep];
    PGOverlayDecision *decision = [gate decisionForScreen:screen application:(id)[NSObject new]];
    [feedback observeProtectedDecision:decision];
    if(decision.action == PGOverlayActionNone) [feedback observeScreen:screen];
    else if(decision.action == PGOverlayActionOperate && decision.operate.act.length > 0)
    {
        PGExecutionPolicy *policy = [[PGExecutionPolicy alloc] initWithAllowsRestart:YES];
        [policy observeDecision:decision scene:@"image"];
        PGOperateResult result = [TraceWithPolicy(decision.operate, screen.nodes, NO, policy)[@"result"] integerValue];
        [feedback noteProtectedExecution:decision.operate result:result];
    }
    [feedback finishStep];
    return decision;
}

static void FeedbackImageReturn(PGExplorationFeedback *feedback, PGImageGate *gate, PGStepScreen *home)
{
    PGOverlayDecision *hold = FeedbackImageStep(feedback, gate, home);
    Require(hold.action == PGOverlayActionOperate && hold.operate.act.length == 0 && [hold.outcomeScene isEqual:@"image_preview"],
            @"first business frame must retain an explicitly recognized preview hold without execution");
    PGOverlayDecision *released = FeedbackImageStep(feedback, gate, home);
    Require(released.action == PGOverlayActionNone, @"second business frame must let ordinary feedback observe the return");
}

static NSArray<NSDictionary *> *ExcursionEvents(PGEventLog *log, NSString *stage)
{
    [log finish];
    NSString *lines = [NSString stringWithContentsOfFile:log.filePath encoding:NSUTF8StringEncoding error:NULL];
    NSMutableArray *events = [NSMutableArray array];
    for(NSString *line in [lines componentsSeparatedByString:@"\n"])
    {
        if(line.length == 0) continue;
        NSDictionary *event = [NSJSONSerialization JSONObjectWithData:[line dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL];
        if([event[@"event_type"] isEqual:@"exploration_outcome"] && [event[@"stage"] isEqual:stage]) [events addObject:event];
    }
    return events;
}

#import "interior_point_scenarios.h"

int main(void)
{
    @autoreleasepool {
        NSMutableArray *results = [NSMutableArray array];
        void (^scenario)(NSString *, void (^)(void)) = ^(NSString *name, void (^body)(void)) {
            @try {
                PGResetTestTransport();
                PGHostStepSnapshotNodes = nil;
                body();
                [results addObject:@{@"name": name, @"passed": @YES}];
            } @catch(NSException *exception) {
                [results addObject:@{@"name": name, @"passed": @NO, @"reason": exception.reason ?: exception.name}];
            }
        };
        scenario(@"dynamic_form_types_once", ^{
            PGOverlayGate *gate = [PGOverlayGate new];
            NSArray *nodes = Form(@"answer", NO);
            Require([Decide(gate, nodes, 1).operate.act isEqual:@"TYPE"], @"first form observation should type");
            for(uint64_t frame = 2; frame <= 12; frame++)
            {
                PGOverlayDecision *decision = Decide(gate, nodes, frame);
                Require(decision.action == PGOverlayActionOperate && ![decision.operate.act isEqual:@"TYPE"], @"pixel changes must not reset the fill budget or release the protected form");
            }
        });
        scenario(@"filled_form_exits_after_pixel_change", ^{
            PGOverlayGate *gate = [PGOverlayGate new];
            NSArray *nodes = Form(@"answer", NO);
            Decide(gate, nodes, 1);
            ((PGElementNode *)nodes[0]).value = @"peregrine";
            Require([Decide(gate, nodes, 2).operate.act isEqual:@"BACK"], @"field value changes must lead to exit");
        });
        scenario(@"form_exit_uses_visible_back_after_filling", ^{
            PGOverlayGate *gate = [PGOverlayGate new];
            NSMutableArray *nodes = [Form(@"answer", NO) mutableCopy];
            [nodes addObject:Node(@"Button", @"back", @"Back", (PGElementRect){10, 60, 40, 40})];
            Require([Decide(gate, nodes, 1).operate.act isEqual:@"TYPE"], @"the dedicated flow still gets one fill attempt");
            PGOperate *exit = Decide(gate, nodes, 2).operate;
            Require([exit.act isEqual:@"CLICK"] && exit.rect.left == 10, @"exit must use the visible return control before a blind edge gesture");
        });
        scenario(@"form_back_failure_has_a_finite_escape_ladder", ^{
            PGOverlayGate *gate = [PGOverlayGate new];
            NSArray *nodes = Form(@"answer", NO);
            NSMutableArray *actions = [NSMutableArray array];
            for(uint64_t frame = 1; frame <= 12; frame++)
                [actions addObject:Decide(gate, nodes, frame).operate.act ?: @""];
            Require([[actions filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF == 'BACK'"]] count] == 1, @"an unchanged form must not issue BACK indefinitely");
            Require([actions containsObject:@"SWIPE"] && [actions containsObject:@"RESTART"], @"ineffective back must escalate through dismiss and one restart");
            Require([[actions lastObject] length] == 0, @"exhaustion must stay inside the dedicated gate without more injections");
        });
        scenario(@"one_detection_miss_does_not_refill_the_form", ^{
            PGOverlayGate *gate = [PGOverlayGate new];
            Decide(gate, Form(@"answer", NO), 1);
            PGOverlayDecision *missing = Decide(gate, @[Node(@"Button", @"home", @"Home", (PGElementRect){40, 150, 100, 40})], 2);
            Require(missing.action == PGOverlayActionOperate && missing.operate.act.length == 0, @"one ordinary-looking frame needs observation before generic exploration");
            Require(![Decide(gate, Form(@"answer", NO), 3).operate.act isEqual:@"TYPE"], @"one classification miss must not renew the fill budget");
        });
        scenario(@"different_identified_forms_get_separate_fill_budgets", ^{
            PGOverlayGate *gate = [PGOverlayGate new];
            Decide(gate, Form(@"first.answer", NO), 1);
            Require([Decide(gate, Form(@"second.answer", NO), 2).operate.act isEqual:@"TYPE"], @"distinct entry identities must not inherit the old form's exhausted budget");
        });
        scenario(@"form_restart_policy_and_exhaustion_are_bounded", ^{
            PGOverlayGate *gate = [PGOverlayGate new]; gate.allowsRestart = NO;
            NSInteger injections = 0;
            for(uint64_t frame = 1; frame <= 30; frame++)
            {
                PGOverlayDecision *decision = Decide(gate, Form(@"answer", NO), frame);
                Require(decision.action == PGOverlayActionOperate && ![decision.operate.act isEqual:@"RESTART"], @"skipRestart must hold inside the form gate too");
                if(decision.operate.act.length > 0) injections++;
            }
            Require(injections == 3, @"without a named close or restart, only fill/back/dismiss may inject once each");
        });
        scenario(@"partial_form_observation_keeps_the_visit", ^{
            PGOverlayGate *gate = [PGOverlayGate new];
            NSArray *nodes = Form(@"answer", NO); Decide(gate, nodes, 1);
            Decide(gate, @[(PGElementNode *)nodes[0]], 2);
            Require(![Decide(gate, nodes, 3).operate.act isEqual:@"TYPE"], @"losing word-bank nodes must not refill an anchored form");
        });
        scenario(@"one_reused_cell_identifier_is_not_a_form_continuation", ^{
            PGOverlayGate *gate = [PGOverlayGate new]; Decide(gate, Form(@"answer", NO), 1);
            NSArray *ordinary = @[Node(@"Cell", @"key.0", @"Home content", (PGElementRect){20, 150, 350, 100})];
            PGOverlayDecision *first = Decide(gate, ordinary, 2);
            Require(first.action == PGOverlayActionOperate && first.operate.act.length == 0, @"one shared cell must not cause recovery injections on an ordinary page");
            Require(Decide(gate, ordinary, 3).action == PGOverlayActionNone, @"shared cell identity alone must not keep the form latched");
        });
        scenario(@"button_word_bank_survives_two_missing_field_observations", ^{
            PGOverlayGate *gate = [PGOverlayGate new]; NSArray *nodes = Form(@"answer", NO);
            for(NSUInteger index = 1; index < nodes.count; index++) ((PGElementNode *)nodes[index]).type = @"Button";
            Decide(gate, nodes, 1);
            NSArray *buttons = [nodes subarrayWithRange:NSMakeRange(1, nodes.count - 1)];
            Require(Decide(gate, buttons, 2).action == PGOverlayActionOperate && Decide(gate, buttons, 3).action == PGOverlayActionOperate, @"known word-bank buttons are continuity evidence despite the missing entry");
            Require(![Decide(gate, nodes, 4).operate.act isEqual:@"TYPE"], @"restoring the field must not create another fill attempt");
        });
        scenario(@"repeated_word_cell_identifiers_preserve_bank_multiplicity", ^{
            for(NSNumber *sameLabel in @[@NO, @YES])
            {
                PGOverlayGate *gate = [PGOverlayGate new]; NSArray *nodes = Form(@"answer", NO);
                for(NSUInteger index = 1; index < nodes.count; index++)
                {
                    ((PGElementNode *)nodes[index]).identifier = @"word.cell";
                    if(sameLabel.boolValue) ((PGElementNode *)nodes[index]).label = @"A";
                }
                Decide(gate, nodes, 1); NSArray *bank = [nodes subarrayWithRange:NSMakeRange(1, nodes.count - 1)];
                Require(Decide(gate, bank, 2).action == PGOverlayActionOperate && Decide(gate, bank, 3).action == PGOverlayActionOperate, @"multiple cells must not collapse into a single weak identity");
                Require(![Decide(gate, nodes, 4).operate.act isEqual:@"TYPE"], @"duplicate identifiers or repeated words must not renew the visit");
            }
        });
        scenario(@"changing_bank_labels_do_not_accumulate_obsolete_identity", ^{
            PGOverlayGate *gate = [PGOverlayGate new]; NSArray *nodes = Form(@"answer", NO);
            for(NSUInteger index = 1; index < nodes.count; index++) ((PGElementNode *)nodes[index]).identifier = @"word.cell";
            Decide(gate, nodes, 1);
            for(uint64_t frame = 2; frame <= 4; frame++)
            {
                for(NSUInteger index = 1; index < nodes.count; index++) ((PGElementNode *)nodes[index]).label = [NSString stringWithFormat:@"%llu-%lu", frame, (unsigned long)index];
                Decide(gate, nodes, frame);
            }
            NSArray *bank = [nodes subarrayWithRange:NSMakeRange(1, nodes.count - 1)];
            Require(Decide(gate, bank, 5).action == PGOverlayActionOperate && Decide(gate, bank, 6).action == PGOverlayActionOperate, @"continuity must compare with the current bank, not every old word ever observed");
            Require(![Decide(gate, nodes, 7).operate.act isEqual:@"TYPE"], @"changing vocabulary must not renew the fill budget");
        });
        scenario(@"anonymous_entry_identity_is_scoped_to_its_activity", ^{
            PGOverlayGate *gate = [PGOverlayGate new];
            NSArray *nodes = Form(@"", NO); ((PGElementNode *)nodes[0]).value = @"filled";
            PGOverlayDecision *exit = DecideAtActivity(gate, nodes, 1, @"Example.Form"); [gate noteDecision:exit succeeded:YES];
            NSArray *ordinary = @[Node(@"TextField", @"", @"", (PGElementRect){40, 150, 250, 40})];
            PGOverlayDecision *first = DecideAtActivity(gate, ordinary, 2, @"Example.Home");
            Require(first.action == PGOverlayActionOperate && first.operate.act.length == 0, @"the same anonymous field type on another page must not receive a recovery gesture");
            Require(DecideAtActivity(gate, ordinary, 3, @"Example.Home").action == PGOverlayActionNone, @"activity-scoped departure must release the ordinary page");
        });
        scenario(@"animated_pixel_frames_do_not_end_a_semantically_present_form", ^{
            PGResetTestTransport(); PGOverlayGate *gate = [PGOverlayGate new];
            NSArray *nodes = Form(@"answer", NO); ((PGElementNode *)nodes[0]).value = @"filled";
            PGOverlayDecision *exit = Decide(gate, nodes, 1); [gate noteDecision:exit succeeded:YES];
            PGHostStepSnapshotNodes = nodes;
            for(uint64_t frame = 2; frame <= 5; frame++)
            {
                PGStepScreen *pixels = [PGStepScreen new]; pixels.nodes = @[Node(@"Image", @"", @"", (PGElementRect){30, 120, 900, 900})];
                pixels.screenSize = CGSizeMake(390, 844); pixels.pixelSize = CGSizeMake(1170, 2532); pixels.usePoints = NO; pixels.fingerprint = frame; pixels.activity = @"Example.Form";
                Require([gate decisionForScreen:pixels application:(id)[NSObject new]].action == PGOverlayActionOperate, @"nonempty pixel blocks are not semantic exit evidence");
            }
            Require(![Decide(gate, nodes, 6).operate.act isEqual:@"TYPE"], @"animation plus later snapshot must not renew the visit");
            PGResetTestTransport();
        });
        scenario(@"failed_empty_or_slow_form_snapshot_keeps_the_protected_hold", ^{
            for(NSNumber *mode in @[@0, @1, @2])
            {
                PGResetTestTransport(); PGOverlayGate *gate = [PGOverlayGate new]; NSArray *nodes = Form(@"answer", NO);
                Decide(gate, nodes, 1);
                PGHostStepSnapshotNodes = mode.integerValue == 0 ? @[] : nodes;
                PGTestSnapshotFailure = mode.integerValue == 1 ? @"unreadable" : nil;
                PGTestQueryMillis = mode.integerValue == 2 ? 2000 : 0;
                for(uint64_t frame = 2; frame <= 3; frame++)
                {
                    PGStepScreen *pixels = [PGStepScreen new]; pixels.nodes = @[Node(@"Image", @"", @"", (PGElementRect){30, 120, 900, 900})];
                    pixels.screenSize = CGSizeMake(390, 844); pixels.pixelSize = CGSizeMake(1170, 2532); pixels.usePoints = NO; pixels.fingerprint = frame;
                    PGOverlayDecision *decision = [gate decisionForScreen:pixels application:(id)[NSObject new]];
                    Require(decision.action == PGOverlayActionOperate && decision.operate.act.length == 0, @"unavailable semantic evidence must wait rather than inject or confirm departure");
                }
                PGResetTestTransport(); PGHostStepSnapshotNodes = nil;
                Require(![Decide(gate, nodes, 4).operate.act isEqual:@"TYPE"], @"failed/empty/slow observations must not renew the fill budget");
            }
        });
        scenario(@"field_identifier_loss_and_value_animation_do_not_refill", ^{
            PGOverlayGate *gate = [PGOverlayGate new];
            NSArray *nodes = Form(@"answer", NO); Decide(gate, nodes, 1);
            ((PGElementNode *)nodes[0]).identifier = @"";
            ((PGElementNode *)nodes[0]).label = @"validation changed";
            ((PGElementNode *)nodes[0]).value = @"pending";
            Require(![Decide(gate, nodes, 2).operate.act isEqual:@"TYPE"], @"weaker observation identity must not create another visit");
        });
        scenario(@"temporary_ad_does_not_renew_a_form_visit", ^{
            PGOverlayGate *gate = [PGOverlayGate new]; Decide(gate, Form(@"answer", NO), 1);
            NSArray *ad = @[Node(@"Button", @"install", @"Install", (PGElementRect){40, 650, 300, 50}), Node(@"Button", @"skip", @"Skip ad", (PGElementRect){300, 60, 70, 40})];
            PGOverlayDecision *decision = Decide(gate, ad, 2);
            Require(![decision.operate.text.lowercaseString containsString:@"install"], @"the covering ad must keep its dedicated close rule");
            Require(![Decide(gate, Form(@"answer", NO), 3).operate.act isEqual:@"TYPE"], @"the underlying form's fill attempt survives the ad");
        });
        scenario(@"unreadable_observations_cannot_confirm_a_form_exit", ^{
            NSMutableArray *events = [NSMutableArray array]; PGFormRecovery *form = FormMachine(events);
            ObserveForm(form, Form(@"answer", NO), YES, YES); [form noteActionSucceeded:YES];
            ObserveForm(form, Form(@"answer", NO), YES, YES); [form noteActionSucceeded:YES];
            Require(ObserveForm(form, @[], NO, NO) == PGFormStepWait && ObserveForm(form, @[], NO, NO) == PGFormStepWait, @"empty/error frames must keep the protected hold");
            Require(FormEvents(events, @"exited") == 0 && FormEvents(events, @"unconfirmed_exit") == 0, @"unreadable does not mean the form disappeared");
        });
        scenario(@"exit_confirmation_requires_two_observations_after_success", ^{
            NSMutableArray *events = [NSMutableArray array]; PGFormRecovery *form = FormMachine(events);
            NSArray *nodes = Form(@"answer", NO);
            ObserveForm(form, nodes, YES, YES); [form noteActionSucceeded:YES];
            ObserveForm(form, nodes, YES, YES); [form noteActionSucceeded:YES];
            Require(FormEvents(events, @"exited") == 0, @"successful command is not recovered yet");
            Require(ObserveForm(form, @[], NO, YES) == PGFormStepWait && FormEvents(events, @"exited") == 0, @"first missing frame is only provisional");
            Require(ObserveForm(form, @[], NO, YES) == PGFormStepNone && FormEvents(events, @"exited") == 1, @"a second readable departure confirms the exit");
            ObserveForm(form, @[], NO, YES);
            Require(FormEvents(events, @"exited") == 1, @"a confirmed exit is counted once");
        });
        scenario(@"failed_or_unreported_exit_does_not_claim_recovery", ^{
            for(NSNumber *feedback in @[@NO, @YES])
            {
                NSMutableArray *events = [NSMutableArray array]; PGFormRecovery *form = FormMachine(events);
                ObserveForm(form, Form(@"answer", NO), YES, YES); [form noteActionSucceeded:YES];
                ObserveForm(form, Form(@"answer", NO), YES, YES);
                if(feedback.boolValue) [form noteActionSucceeded:NO];
                ObserveForm(form, @[], NO, YES); ObserveForm(form, @[], NO, YES);
                Require(FormEvents(events, @"exited") == 0 && FormEvents(events, @"unconfirmed_exit") == 1, @"missing or failed execution feedback must remain unconfirmed");
            }
        });
        scenario(@"form_reappearance_invalidates_provisional_recovery", ^{
            NSMutableArray *events = [NSMutableArray array]; PGFormRecovery *form = FormMachine(events);
            NSArray *nodes = Form(@"answer", NO);
            ObserveForm(form, nodes, YES, YES); [form noteActionSucceeded:YES];
            ObserveForm(form, nodes, YES, YES); [form noteActionSucceeded:YES];
            ObserveForm(form, @[], NO, YES);
            ObserveForm(form, nodes, YES, YES); [form noteActionSucceeded:NO];
            ObserveForm(form, @[], NO, YES); ObserveForm(form, @[], NO, YES);
            Require(FormEvents(events, @"exited") == 0, @"reappearing form invalidates the previous command's provisional exit");
        });
        scenario(@"higher_priority_gate_interrupts_consecutive_exit_observations", ^{
            PGOverlayGate *gate = [PGOverlayGate new];
            NSArray *nodes = Form(@"answer", NO); ((PGElementNode *)nodes[0]).value = @"filled";
            [gate beginStep]; PGOverlayDecision *exit = Decide(gate, nodes, 1); [gate noteDecision:exit succeeded:YES];
            NSArray *home = @[Node(@"Button", @"home", @"Home", (PGElementRect){40, 150, 100, 40})];
            [gate beginStep]; Decide(gate, home, 2);
            [gate beginStep]; // A system alert consumes this whole loop.
            [gate beginStep];
            Require(Decide(gate, home, 3).action == PGOverlayActionOperate, @"a skipped loop must break consecutive observation evidence");
            [gate beginStep]; Require(Decide(gate, home, 4).action == PGOverlayActionNone, @"two fresh valid observations release the gate after interruption");
        });
        scenario(@"real_form_execution_failure_is_reported_without_false_recovery", ^{
            NSDictionary *trace = ExecuteFormExit(YES);
            Require([trace[@"result"] integerValue] == PGOperateResultExecutionFailed && [trace[@"case_failures"] integerValue] == 1, @"execute the production player failure path");
            Require([trace[@"metrics"][@"form_action_failures"] integerValue] == 1 && [trace[@"metrics"][@"form_unconfirmed_exits"] integerValue] == 1 && [trace[@"metrics"][@"form_confirmed_exits"] integerValue] == 0, @"real gate/player/feedback/log aggregation must distinguish failure from recovery");
        });
        scenario(@"real_form_execution_success_is_confirmed_by_later_observation", ^{
            NSDictionary *trace = ExecuteFormExit(NO);
            Require([trace[@"result"] integerValue] == PGOperateResultSuccess && [trace[@"metrics"][@"form_confirmed_exits"] integerValue] == 1, @"actual production feedback plus later observations must reach the confirmed-exit metric");
        });
        scenario(@"failed_form_typing_consumes_only_one_fill_attempt", ^{
            PGOverlayGate *gate = [PGOverlayGate new]; NSArray *nodes = Form(@"answer", NO);
            PGOverlayDecision *fill = Decide(gate, nodes, 1);
            PGResetTestTransport(); PGTestKeyboardPresent = NO;
            PGTestSnapshotNodes = nodes; // Fresh unchanged form, not a disappearing source.
            NSDictionary *trace = Trace(fill.operate, nodes, NO);
            [gate noteDecision:fill succeeded:[trace[@"result"] integerValue] == PGOperateResultSuccess];
            Require([trace[@"result"] integerValue] == PGOperateResultExecutionFailed && ![Decide(gate, nodes, 2).operate.act isEqual:@"TYPE"], @"a failed focus/type must lead to exit rather than repeated text injection");
        });
        scenario(@"pixel_form_targets_are_converted_to_screen_points", ^{
            PGOverlayGate *gate = [PGOverlayGate new];
            NSMutableArray *nodes = [Form(@"answer", NO) mutableCopy];
            [nodes addObject:Node(@"Button", @"back", @"Back", (PGElementRect){10, 60, 40, 40})];
            for(PGElementNode *node in nodes) { PGElementRect r = node.rect; node.rect = (PGElementRect){r.left * 3, r.top * 3, r.width * 3, r.height * 3}; }
            PGStepScreen *screen = [PGStepScreen new]; screen.nodes = nodes; screen.screenSize = CGSizeMake(390, 844); screen.pixelSize = CGSizeMake(1170, 2532); screen.usePoints = NO; screen.fingerprint = 1;
            PGOperate *fill = [gate decisionForScreen:screen application:(id)[NSObject new]].operate;
            Require([fill.act isEqual:@"TYPE"] && fill.rect.left == 40 && fill.rect.top == 150 && fill.rect.width == 250, @"pixel observations must focus the actual point-space field");
            screen.fingerprint = 2;
            PGOperate *close = [gate decisionForScreen:screen application:(id)[NSObject new]].operate;
            Require([close.act isEqual:@"CLICK"] && close.rect.left == 10 && close.rect.top == 60, @"visible close must share the same coordinate conversion");
            Require(((PGElementNode *)nodes[0]).rect.left == 120, @"conversion must preserve the source observation");
        });
        scenario(@"shared_coordinate_scaling_keeps_paths_and_identity", ^{
            PGOperate *operate = [PGOperate new]; operate.act = @"SWIPE"; operate.actionID = @"stable";
            operate.rect = (PGElementRect){120, 300, 600, 120}; operate.path = @[@{@"x": @120, @"y": @300}, @{@"x": @600, @"y": @900}];
            [operate scaleFromSize:CGSizeMake(1170, 2532) toSize:CGSizeMake(390, 844)];
            Require(operate.rect.left == 40 && [operate.path[1][@"y"] integerValue] == 300 && [operate.actionID isEqual:@"stable"], @"the reused converter must preserve path scaling and semantic identity");
            [operate scaleFromSize:CGSizeZero toSize:CGSizeMake(390, 844)];
            Require(operate.rect.left == 40, @"invalid coordinate spaces must retain existing no-conversion behavior");
        });
        scenario(@"localized_form_returns_are_named_exits", ^{
            for(NSString *label in @[@"返回", @"Back", @"Volver", @"Voltar", @"Retour", @"Zurück", @"戻る", @"뒤로", @"Indietro", @"Назад", @"رجوع", @"Kembali", @"Geri", @"Quay lại", @"กลับ", @"वापस"])
            {
                NSMutableArray *nodes = [Form(@"answer", NO) mutableCopy]; ((PGElementNode *)nodes[0]).value = @"filled";
                [nodes addObject:Node(@"Button", @"nav", label, (PGElementRect){10, 60, 40, 40})];
                Require([Decide([PGOverlayGate new], nodes, 1).operate.act isEqual:@"CLICK"], @"localized return labels must not lose visible-button priority");
            }
        });
        scenario(@"unnamed_form_corner_is_not_an_exit_target", ^{
            NSMutableArray *nodes = [Form(@"answer", NO) mutableCopy]; ((PGElementNode *)nodes[0]).value = @"filled";
            [nodes addObject:Node(@"Button", @"", @"", (PGElementRect){10, 60, 40, 40})];
            Require([Decide([PGOverlayGate new], nodes, 1).operate.act isEqual:@"BACK"], @"an unlabeled task/reward corner must not be clicked as a form exit");
        });
        scenario(@"form_decision_to_gesture_uses_production_chain", ^{
            PGOverlayGate *gate = [PGOverlayGate new];
            NSArray *nodes = Form(@"answer", NO);
            PGOperate *fill = Decide(gate, nodes, 1).operate;
            PGGesture *typing = [PGCommandPlayer gestureForOperate:fill inNodes:nodes screen:CGSizeMake(390, 844)];
            Require(typing.kind == PGGestureKindType && [typing.text isEqual:@"peregrine"], @"gate TYPE must produce a real type gesture");
            Require(typing.start.left >= 40 && typing.start.top >= 150, @"TYPE must focus the detected field");
            PGOperate *exit = Decide(gate, nodes, 2).operate;
            PGGesture *back = [PGCommandPlayer gestureForOperate:exit inNodes:nodes screen:CGSizeMake(390, 844)];
            Require(back.kind == PGGestureKindBack, @"next observation must produce a back gesture, even if typing did not update the field");
        });
        scenario(@"leaving_form_resets_budget", ^{
            PGOverlayGate *gate = [PGOverlayGate new];
            Decide(gate, Form(@"answer", NO), 1);
            Decide(gate, @[Node(@"Button", @"home", @"Home", (PGElementRect){40, 150, 100, 40})], 2);
            Require(Decide(gate, @[Node(@"Button", @"home", @"Home", (PGElementRect){40, 150, 100, 40})], 3).action == PGOverlayActionNone, @"two ordinary observations should release the form gate");
            Require([Decide(gate, Form(@"answer", NO), 4).operate.act isEqual:@"TYPE"], @"a later form visit gets a fresh budget after observed departure");
        });
        scenario(@"temporary_paywall_does_not_reset_underlying_form", ^{
            PGOverlayGate *gate = [PGOverlayGate new];
            NSArray *form = Form(@"answer", NO);
            Decide(gate, form, 1);
            NSArray *paywall = @[Node(@"Button", @"subscribe", @"Subscribe $9.99", (PGElementRect){40, 650, 300, 50}), Node(@"Button", @"back", @"Back", (PGElementRect){10, 60, 40, 40})];
            Decide(gate, paywall, 2);
            Require([Decide(gate, form, 3).operate.act isEqual:@"BACK"], @"temporary modal must not grant another fill attempt");
        });
        scenario(@"dynamic_filled_form_does_not_repeat_close", ^{
            PGOverlayGate *gate = [PGOverlayGate new];
            NSMutableArray *nodes = [Form(@"answer", NO) mutableCopy];
            ((PGElementNode *)nodes[0]).value = @"already filled";
            [nodes addObject:Node(@"Button", @"back", @"Back", (PGElementRect){10, 60, 40, 40})];
            Require([Decide(gate, nodes, 1).operate.act isEqual:@"CLICK"], @"first observation should use visible back control");
            Require([Decide(gate, nodes, 2).operate.act isEqual:@"BACK"], @"pixel changes must not repeat the first close attempt");
        });
        scenario(@"secure_field_is_not_filled", ^{
            Require(Decide([PGOverlayGate new], Form(@"password", YES), 1).action == PGOverlayActionNone, @"secure field must not be filled");
        });
        scenario(@"ordinary_search_is_not_a_task_form", ^{
            NSArray *nodes = @[Node(@"SearchField", @"search", @"Search", (PGElementRect){40, 150, 250, 40}), Node(@"Button", @"submit", @"Search", (PGElementRect){40, 220, 100, 40})];
            Require(Decide([PGOverlayGate new], nodes, 1).action == PGOverlayActionNone, @"ordinary search belongs to general exploration");
        });
        scenario(@"paywall_precedes_form", ^{
            NSMutableArray *nodes = [Form(@"answer", NO) mutableCopy];
            [nodes addObject:Node(@"Button", @"subscribe", @"Subscribe $9.99", (PGElementRect){40, 650, 300, 50})];
            [nodes addObject:Node(@"Button", @"back", @"Back", (PGElementRect){10, 60, 40, 40})];
            PGOverlayDecision *decision = Decide([PGOverlayGate new], nodes, 1);
            Require(decision.action == PGOverlayActionOperate, @"paywall must be handled by its gate");
            Require([decision.operate.act isEqual:@"CLICK"] && decision.operate.rect.left == 10, @"paywall must select back, not form or purchase");
        });
        scenario(@"form_inline_clear_and_visibility_controls_are_never_page_exits", ^{
            for(NSString *type in @[@"TextField", @"SecureTextField", @"TextView", @"SearchField"])
            {
                NSMutableArray *nodes = [Form(@"answer", NO) mutableCopy];
                PGElementNode *entry = nodes.firstObject; entry.value = @"filled"; entry.type = type;
                if([type isEqual:@"SecureTextField"] || [type isEqual:@"SearchField"]) [nodes addObject:Node(@"TextField", @"answer2", @"", (PGElementRect){40, 220, 250, 40})];
                [nodes addObject:Node(@"Image", @"", @"close", (PGElementRect){260, 158, 22, 22})];
                [nodes addObject:Node(@"Button", @"", @"Cancel", (PGElementRect){292, 156, 30, 30})];
                [nodes addObject:Node(@"Button", @"back", @"Back", (PGElementRect){10, 60, 44, 44})];
                // Avoid the optional one fill: first visit may fill answer2.
                PGOverlayGate *gate = [PGOverlayGate new]; PGOverlayDecision *d = Decide(gate, nodes, 1);
                if([d.operate.act isEqual:@"TYPE"]) d = Decide(gate, nodes, 2);
                Require([d.operate.act isEqual:@"CLICK"] && d.operate.rect.top == 60, @"inline X/Cancel beside an entry is not the page Back");
            }
        });
        scenario(@"form_without_page_exit_uses_back_and_keeps_text_instead_of_clearing", ^{
            NSMutableArray *nodes = [Form(@"answer", NO) mutableCopy]; ((PGElementNode *)nodes.firstObject).value = @"filled";
            [nodes addObject:Node(@"Button", @"", @"X", (PGElementRect){260, 158, 22, 22})];
            Require([Decide([PGOverlayGate new], nodes, 1).operate.act isEqual:@"BACK"], @"no page close must use back rather than erase the form input");
        });
        scenario(@"form_page_close_above_entry_survives_keyboard_and_inline_x_changes", ^{
            for(NSNumber *y in @[@150, @220])
            {
                NSMutableArray *nodes = [Form(@"answer", NO) mutableCopy]; PGElementNode *entry = nodes.firstObject;
                entry.rect = (PGElementRect){40, y.integerValue, 250, 40}; entry.value = @"filled";
                [nodes addObject:Node(@"Button", @"", @"X", (PGElementRect){260, y.integerValue + 8, 22, 22})];
                [nodes addObject:Node(@"Button", @"", @"Close", (PGElementRect){330, 60, 44, 44})];
                PGOverlayDecision *d = Decide([PGOverlayGate new], nodes, 1);
                Require([d.operate.act isEqual:@"CLICK"] && d.operate.rect.top == 60, @"current entry position cannot hide a separate page exit");
            }
        });
        scenario(@"short_labeled_home_images_are_not_a_text_word_bank", ^{
            NSMutableArray *nodes = [NSMutableArray array];
            for(NSInteger i = 0; i < 8; i++)
                [nodes addObject:Node(@"Image", @"", [NSString stringWithFormat:@"icon_%ld", (long)i], (PGElementRect){20 + (i % 4) * 90, 100 + (i / 4) * 250, 50, 50})];
            Require(Decide([PGOverlayGate new], nodes, 1).action == PGOverlayActionNone, @"short image names on an ordinary page are not text-entry task evidence");
        });
        scenario(@"large_navigation_tiles_are_not_a_word_bank", ^{
            NSMutableArray *nodes = [NSMutableArray array];
            for(NSInteger i = 0; i < 6; i++)
                [nodes addObject:Node(@"Button", @"", [NSString stringWithFormat:@"Topic %ld", (long)i], (PGElementRect){20 + (i % 2) * 180, 100 + (i / 2) * 180, 160, 150})];
            Require(Decide([PGOverlayGate new], nodes, 1).action == PGOverlayActionNone, @"large labeled navigation cards cannot initiate form recovery");
        });
        scenario(@"search_field_with_compact_suggestions_is_not_a_task_form", ^{
            NSMutableArray *nodes = [Form(@"query", NO) mutableCopy];
            ((PGElementNode *)nodes.firstObject).type = @"SearchField";
            Require(Decide([PGOverlayGate new], nodes, 1).action == PGOverlayActionNone, @"search suggestions belong to ordinary exploration, not forced form exit");
        });
        scenario(@"six_compact_text_buttons_without_entry_still_protect_a_word_bank", ^{
            NSMutableArray *nodes = [NSMutableArray array];
            for(NSInteger i = 0; i < 6; i++)
                [nodes addObject:Node(@"Button", @"", [NSString stringWithFormat:@"Word%ld", (long)i], (PGElementRect){20 + (i % 3) * 120, 400 + (i / 3) * 60, 80, 40})];
            PGOverlayDecision *decision = Decide([PGOverlayGate new], nodes, 1);
            Require(decision.action == PGOverlayActionOperate && ![decision.operate.act isEqual:@"CLICK"], @"a genuine compact word bank must remain protected without an entry field");
        });
        scenario(@"ad_precedes_form_and_avoids_store", ^{
            NSMutableArray *nodes = [Form(@"answer", NO) mutableCopy];
            [nodes addObject:Node(@"Button", @"install", @"Install", (PGElementRect){40, 650, 300, 50})];
            [nodes addObject:Node(@"Button", @"skip", @"Skip ad", (PGElementRect){300, 60, 70, 40})];
            PGOverlayDecision *decision = Decide([PGOverlayGate new], nodes, 1);
            Require(decision.action == PGOverlayActionOperate, @"ad must stay in its gate");
            Require(![decision.operate.act isEqual:@"TYPE"], @"ad must not type into underlying form");
            Require(![decision.operate.text.lowercaseString containsString:@"install"], @"ad CTA must not be explored");
        });
        scenario(@"coordinate_only_one_pixel_target_is_valid", ^{
            PGOperate *operate = [PGOperate new];
            operate.act = @"CLICK";
            operate.rect = (PGElementRect){20, 100, 1, 1};
            PGGesture *gesture = [PGCommandPlayer gestureForOperate:operate inNodes:@[] screen:CGSizeMake(390, 844)];
            Require(gesture.kind == PGGestureKindTap && gesture.start.left == 20 && gesture.start.top == 100, @"1x1 can be a deliberate gate coordinate");
        });
        scenario(@"full_control_becomes_one_pixel_gesture", ^{
            for(NSInteger index = 0; index < 100; index++) {
                PGOperate *operate = [PGOperate clickOnNode:Node(@"Button", @"play", @"Play", (PGElementRect){40, 100, 120, 60})];
                PGGesture *gesture = [PGCommandPlayer gestureForOperate:operate inNodes:@[] screen:CGSizeMake(390, 844)];
                Require(gesture.kind == PGGestureKindTap && gesture.start.width == 1 && gesture.start.height == 1, @"gesture point is not the source control size");
                Require(gesture.start.left >= 40 && gesture.start.left < 160 && gesture.start.top >= 100 && gesture.start.top < 160, @"tap must stay inside the source control");
            }
        });
        scenario(@"gesture_conversion_preserves_action_evidence", ^{
            PGOperate *operate = [PGOperate clickOnNode:Node(@"Button", @"play", @"Play", (PGElementRect){40, 100, 120, 60})];
            operate.throttle = 700;
            operate.actionID = @"action-1";
            NSDictionary *before = [operate dictionary];
            PGGesture *gesture = [PGCommandPlayer gestureForOperate:operate inNodes:@[] screen:CGSizeMake(390, 844)];
            Require([[operate dictionary] isEqual:before], @"conversion must not replace source bounds with a 1x1 point in action evidence");
            Require(gesture.kind == PGGestureKindTap && gesture.duration == 0.7, @"conversion must preserve tap timing");
        });
        scenario(@"empty_click_target_is_not_executable", ^{
            PGOperate *operate = [PGOperate new];
            operate.act = @"CLICK";
            PGGesture *gesture = [PGCommandPlayer gestureForOperate:operate inNodes:@[] screen:CGSizeMake(390, 844)];
            Require(gesture.kind == PGGestureKindNone, @"empty coordinate target must not turn into a tap");
        });
        scenario(@"moved_control_is_resolved_from_current_nodes", ^{
            PGOperate *operate = [PGOperate operateFromDictionary:@{@"act": @"CLICK_ID", @"id": @"play", @"pos": @[@40, @100, @120, @60]}];
            PGGesture *gesture = [PGCommandPlayer gestureForOperate:operate inNodes:@[Node(@"Button", @"play", @"Play", (PGElementRect){200, 300, 100, 60})] screen:CGSizeMake(390, 844)];
            Require(gesture.kind == PGGestureKindTap && gesture.start.left >= 200 && gesture.start.top >= 300, @"selector resolution must use fresh geometry");
        });
        scenario(@"missing_control_does_not_use_stale_coordinate", ^{
            PGOperate *operate = [PGOperate operateFromDictionary:@{@"act": @"CLICK_ID", @"id": @"missing", @"pos": @[@40, @100, @120, @60]}];
            PGGesture *gesture = [PGCommandPlayer gestureForOperate:operate inNodes:@[] screen:CGSizeMake(390, 844)];
            Require(gesture.kind == PGGestureKindNone && gesture.unresolved, @"missing selector must not tap stale coordinates");
        });
        scenario(@"purchase_controls_are_filtered_across_languages", ^{
            for(NSString *label in @[@"Subscribe", @"購読", @"구독", @"9,99 €"]) {
                PGElementNode *node = Node(@"Button", @"buy", label, (PGElementRect){40, 100, 120, 60});
                Require(![PGActionFilter includeNode:node kind:PGActionFilterEnabled visits:0], [@"purchase leaked: " stringByAppendingString:label]);
            }
        });
        scenario(@"semantic_signature_survives_pixel_changes", ^{
            PGBlockRecovery *recovery = [PGBlockRecovery new];
            NSMutableArray *nodes = [NSMutableArray array];
            for(NSInteger index = 0; index < 4; index++)
                [nodes addObject:Node(@"Button", [NSString stringWithFormat:@"control.%ld", (long)index], @"Control", (PGElementRect){20, 100 + index * 60, 120, 40})];
            NSString *first = [recovery signatureForNodes:nodes fingerprint:1 activity:@"Example.Home"];
            NSString *second = [recovery signatureForNodes:nodes fingerprint:2 activity:@"Example.Home"];
            Require([first isEqual:second], @"pixel drift must not masquerade as page progress");
            NSString *other = [recovery signatureForNodes:nodes fingerprint:2 activity:@"Example.Detail"];
            Require(![first isEqual:other], @"different activities must not collapse into one page");
        });
        scenario(@"slow_element_query_is_separate_from_click", ^{
            PGResetTestTransport();
            PGTestQueryMillis = 60000;
            PGTestInjectionMillis = 100;
            PGElementNode *node = Node(@"Button", @"play", @"Play", (PGElementRect){40, 100, 120, 60});
            XCUIElement *element = [XCUIElement new];
            element.identifier = @"play"; element.label = @"Play"; element.exists = YES;
            element.elementType = XCUIElementTypeButton;
            element.frame = CGRectMake(40, 100, 120, 60);
            PGTestElements = @[element];
            NSDictionary *trace = Trace([PGOperate clickOnNode:node], @[node], YES);
            NSDictionary *timeout = Event(trace, @"action_timeout");
            Require([timeout[@"timing"][@"slowest_phase"] isEqual:@"resolve_element"], @"slow query must not be diagnosed as injection");
            Require([timeout[@"timing"][@"phases_ms"][@"resolve_element"] integerValue] == 60000, @"query timing must use the actual execution phase");
            Require([timeout[@"timing"][@"phases_ms"][@"inject_gesture"] integerValue] == 0 && PGTestTapCount == 0, @"an expired query must not start a gesture");
            Require([trace[@"result"] integerValue] == PGOperateResultTargetNotFound && [trace[@"failures"] integerValue] == 1, @"slow query cancellation must retain the real failed preparation in case accounting");
            Require([trace[@"anomalies"][@"anomalies"][@"action_timeout"] integerValue] == 1, @"timeout must reach the real anomaly aggregator");
        });
        scenario(@"ordinary_idle_budget_wraps_actual_player_once", ^{
            PGResetTestTransport();PGIdleFixtureTimeout=60;PGIdleFixtureWrites=0;
            PGExecutionPolicy *policy=[[PGExecutionPolicy alloc] initWithAllowsRestart:NO];policy.ordinaryIdleWaitLimit=2;
            NSDictionary *trace=TraceWithPolicy([PGOperate clickOnNode:Node(@"Image",@"",@"",(PGElementRect){40,100,120,60})],@[],NO,policy);
            Require(PGTestTapCount==1 && PGIdleFixtureWrites==2 && PGIdleFixtureTimeout==60,@"real Player performs one input and restores runtime timeout");
            Require([Event(trace,@"execution_idle_budget")[@"applied"] boolValue] && [Event(trace,@"execution_idle_budget")[@"restored"] boolValue],@"budget diagnostics identify the actual adapter");
        });
        scenario(@"protected_dedicated_close_does_not_change_idle_runtime", ^{
            PGResetTestTransport();PGIdleFixtureTimeout=60;PGIdleFixtureWrites=0;
            PGExecutionPolicy *policy=[[PGExecutionPolicy alloc] initWithAllowsRestart:NO];policy.ordinaryIdleWaitLimit=2;
            PGOperate *close=[PGOperate clickOnNode:Node(@"Image",@"",@"",(PGElementRect){40,100,120,60})];
            [policy authorizeCoverDismissal:close];
            NSDictionary *trace=TraceWithPolicy(close,@[],NO,policy);
            Require(PGTestTapCount==1 && PGIdleFixtureWrites==0 && Event(trace,@"execution_idle_budget").count==0,@"authorized protected input retains original wait path");
        });
        scenario(@"ordinary_idle_budget_keeps_foreground_injection_guard", ^{
            PGResetTestTransport();PGIdleFixtureTimeout=60;PGIdleFixtureWrites=0;PGTestBackgroundOnStateRead=2;
            PGExecutionPolicy *policy=[[PGExecutionPolicy alloc] initWithAllowsRestart:NO];policy.ordinaryIdleWaitLimit=2;
            NSDictionary *trace=TraceWithPolicy([PGOperate clickOnNode:Node(@"Image",@"",@"",(PGElementRect){40,100,120,60})],@[],NO,policy);
            Require(PGTestTapCount==0 && PGIdleFixtureTimeout==60 && [trace[@"result"] integerValue]==PGOperateResultSkipped,@"foreground loss still forbids injection");
        });
        scenario(@"slow_coordinate_click_is_identified_without_guessing_cause", ^{
            PGResetTestTransport();
            PGTestInjectionMillis = 60000;
            NSDictionary *trace = Trace([PGOperate clickOnNode:Node(@"Image", @"", @"", (PGElementRect){40, 100, 120, 60})], @[], NO);
            NSDictionary *timeout = Event(trace, @"action_timeout");
            Require([timeout[@"timing"][@"slowest_phase"] isEqual:@"inject_gesture"], @"coordinate tap latency must be recorded at injection");
            Require([timeout[@"action"][@"duration_ms"] integerValue] == 60000, @"monotonic total must match transport latency");
            Require(timeout[@"timeout_class"] == nil && [timeout[@"result"] isEqual:@"success"], @"duration alone must not claim quiescence or app failure");
            Require([Event(trace, @"action_start")[@"action"][@"target"] isEqual:timeout[@"action"][@"target"]], @"source target identity must stay stable across events");
            NSArray *phases = [trace[@"events"] filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"event_type == 'action_phase' AND phase == 'inject_gesture'"]];
            Require(phases.count == 1, @"injection needs a phase-start event before its potentially blocking call");
        });
        scenario(@"injection_failure_keeps_failure_phase", ^{
            PGResetTestTransport();
            PGTestInjectionMillis = 25; PGTestInjectionFailures = 1;
            NSDictionary *trace = Trace([PGOperate clickOnNode:Node(@"Image", @"", @"", (PGElementRect){40, 100, 120, 60})], @[], NO);
            Require([trace[@"result"] integerValue] == PGOperateResultExecutionFailed && [trace[@"failures"] integerValue] == 1, @"execution exceptions must remain failures");
            Require([Event(trace, @"action_end")[@"timing"][@"failure_phase"] isEqual:@"inject_gesture"], @"final app-state read must not overwrite the exception phase");
            Require(Event(trace, @"action_timeout").count == 0, @"fast failure must not be relabelled timeout");
        });
        scenario(@"element_fallback_accumulates_injection_time", ^{
            PGResetTestTransport();
            PGTestInjectionMillis = 25; PGTestInjectionFailures = 1;
            PGElementNode *node = Node(@"Button", @"play", @"Play", (PGElementRect){40, 100, 120, 60});
            XCUIElement *element = [XCUIElement new];
            element.identifier = @"play"; element.label = @"Play"; element.exists = YES;
            element.elementType = XCUIElementTypeButton;
            element.frame = CGRectMake(40, 100, 120, 60); PGTestElements = @[element];
            NSDictionary *trace = Trace([PGOperate clickOnNode:node], @[node], YES);
            // Correction after before/red-baseline captured the real duplicate
            // injection failure: a thrown tap may already have reached the app.
            // Keep this historical test name, but never require a second tap to
            // turn that uncertain outcome into success. Phase accumulation has
            // independent coverage in timing_finish_is_idempotent_and_phases_accumulate.
            Require(PGTestTapCount == 1 && [trace[@"result"] integerValue] == PGOperateResultExecutionFailed, @"failed named injection must not retry at the old coordinates");
            Require([Event(trace, @"action_end")[@"timing"][@"phases_ms"][@"inject_gesture"] integerValue] == 25, @"failure timing must contain only the single attempted injection");
            Require([trace[@"failures"] integerValue] == 1 && [Event(trace, @"action_end")[@"timing"][@"failure_phase"] isEqual:@"inject_gesture"], @"a failed injection must count once and retain its failure phase");
        });
        scenario(@"slow_text_entry_is_separate_from_focus_tap", ^{
            PGResetTestTransport();
            PGTestInjectionMillis = 100; PGTestTextMillis = 60000;
            PGOperate *operate = [PGOperate clickOnNode:Form(@"answer", NO)[0]];
            operate.act = @"TYPE"; operate.text = @"test";
            NSDictionary *timeout = Event(Trace(operate, @[], NO), @"action_timeout");
            Require([timeout[@"timing"][@"slowest_phase"] isEqual:@"inject_text"], @"typing latency must not be assigned to the focus tap");
            Require([timeout[@"timing"][@"phases_ms"][@"inject_gesture"] integerValue] == 100, @"focus duration must remain distinct");
        });
        scenario(@"snapshot_resolution_has_its_own_budget_evidence", ^{
            PGResetTestTransport();
            PGTestQueryMillis = 60000;
            PGTestSnapshotNodes = @[Node(@"Button", @"play", @"Play", (PGElementRect){40, 100, 120, 60})];
            PGOperate *operate = [PGOperate operateFromDictionary:@{@"act": @"CLICK_ID", @"id": @"play"}];
            NSDictionary *timeout = Event(Trace(operate, @[], NO), @"action_timeout");
            Require([timeout[@"timing"][@"slowest_phase"] isEqual:@"resolve_snapshot"], @"snapshot acquisition must not be reported as click latency");
        });
        scenario(@"query_exception_is_an_execution_failure", ^{
            PGResetTestTransport();
            PGTestQueryFailures = 1;
            PGElementNode *node = Node(@"Button", @"play", @"Play", (PGElementRect){40, 100, 120, 60});
            NSDictionary *trace = Trace([PGOperate clickOnNode:node], @[node], YES);
            Require([trace[@"result"] integerValue] == PGOperateResultExecutionFailed && PGTestTapCount == 0, @"query exceptions must not inject a blind fallback");
            Require([Event(trace, @"action_end")[@"timing"][@"failure_phase"] isEqual:@"resolve_element"], @"query exception needs the correct phase");
        });
        scenario(@"timeout_boundary_is_preserved", ^{
            PGResetTestTransport();
            PGTestInjectionMillis = 8000;
            PGElementNode *node = Node(@"Image", @"", @"", (PGElementRect){40, 100, 120, 60});
            Require(Event(Trace([PGOperate clickOnNode:node], @[], NO), @"action_timeout").count == 0, @"threshold equality is not over budget");
            PGTestInjectionMillis = 8001;
            Require(Event(Trace([PGOperate clickOnNode:node], @[], NO), @"action_timeout").count > 0, @"one millisecond over the limit must be reported");
        });
        scenario(@"timing_finish_is_idempotent_and_phases_accumulate", ^{
            __block NSTimeInterval now = 10;
            PGActionTiming *timing = [[PGActionTiming alloc] initWithClock:^NSTimeInterval { return now; }];
            [timing beginPhase:@"query"]; now += 1;
            [timing beginPhase:@"inject"]; now += 2;
            [timing beginPhase:@"query"]; now += 3;
            [timing finish]; now += 100;
            [timing finish]; [timing beginPhase:@"unexpected"];
            Require(timing.durationMillis == 6000 && [[timing fields][@"phases_ms"][@"query"] integerValue] == 4000, @"finished trace must be stable and cumulative");
            Require([[timing fields][@"slowest_phase"] isEqual:@"query"], @"slowest phase must use accumulated time");
        });
        scenario(@"diagnostic_writes_do_not_inflate_action_budget", ^{
            __block NSTimeInterval now = 10;
            PGActionTiming *timing = [[PGActionTiming alloc] initWithClock:^NSTimeInterval { return now; }];
            timing.willBeginPhase = ^(NSString *phase) { now += 0.05; };
            [timing beginPhase:@"query"]; now += 0.01;
            [timing beginPhase:@"inject"]; now += 0.1;
            [timing finish];
            Require(timing.durationMillis == 110, @"new diagnostic writes must not create a false action timeout");
            Require([[timing fields][@"diagnostic_overhead_ms"] integerValue] == 100, @"diagnostic overhead must remain measurable");
        });
        scenario(@"missing_keyboard_reports_the_failure_boundary", ^{
            PGResetTestTransport(); PGTestKeyboardPresent = NO;
            PGOperate *operate = [PGOperate new]; operate.act = @"TYPE"; operate.text = @"test";
            NSDictionary *trace = Trace(operate, @[], NO);
            Require([trace[@"result"] integerValue] == PGOperateResultExecutionFailed && [trace[@"failures"] integerValue] == 1, @"no keyboard must remain an execution failure");
            Require([Event(trace, @"action_end")[@"timing"][@"failure_phase"] isEqual:@"keyboard_query"], @"a returned failure needs its actual phase too");
        });
        scenario(@"slow_correction_is_measured_before_action_execution", ^{
            PGResetTestTransport();
            PGTestQueryMillis = 60000;
            PGClockCorrector *corrector = [PGClockCorrector new];
            PGStepScreen *screen = [PGStepScreen new]; screen.nodes = @[];
            PGOperate *operate = [PGOperate clickOnNode:Node(@"Image", @"", @"", (PGElementRect){40, 100, 120, 60})];
            NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
            PGEventLog *log = [[PGEventLog alloc] initWithDirectory:directory];
            PGClickCorrection *correction = [corrector traceCorrectOperate:operate application:[XCUIApplication new] screen:screen pixelNodes:@[] pixelSize:CGSizeMake(390, 844) log:log];
            [log finish];
            NSString *lines = [NSString stringWithContentsOfFile:log.filePath encoding:NSUTF8StringEncoding error:NULL];
            NSMutableArray *events = [NSMutableArray array];
            for(NSString *line in [lines componentsSeparatedByString:@"\n"])
                if(line.length > 0) [events addObject:[NSJSONSerialization JSONObjectWithData:[line dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL]];
            NSDictionary *end = Event(@{@"events": events}, @"action_prepare_end");
            Require(correction.slow && [end[@"timing"][@"phases_ms"][@"click_correction"] integerValue] == 60000, @"preparation latency must remain visible even before action_start");
            Require(PGTestTapCount == 0 && ![corrector allowsCorrectionForOperate:operate modelClick:YES usePoints:NO correctionDone:NO], @"slow correction must keep its existing cooldown and not inject a tap");
            [[NSFileManager defaultManager] removeItemAtPath:directory error:NULL];
        });
        scenario(@"post_action_state_exception_preserves_timeout_evidence", ^{
            PGResetTestTransport(); PGTestInjectionMillis = 60000; PGTestFailStateRead = 3;
            NSDictionary *trace = Trace([PGOperate clickOnNode:Node(@"Image", @"", @"", (PGElementRect){40, 100, 120, 60})], @[], NO);
            Require([trace[@"result"] integerValue] == PGOperateResultExecutionFailed, @"state query failure must return a bounded failure");
            Require([Event(trace, @"action_end")[@"timing"][@"failure_phase"] isEqual:@"read_app_state"], @"state failure must keep its diagnostic boundary");
            Require(Event(trace, @"action_timeout").count > 0 && [trace[@"failures"] integerValue] == 1, @"post-action state failures must not drop timeout evidence or feedback");
        });
        scenario(@"post_action_state_exception_keeps_the_original_execution_failure", ^{
            PGResetTestTransport(); PGTestInjectionMillis = 25; PGTestInjectionFailures = 1; PGTestFailStateRead = 3;
            NSDictionary *trace = Trace([PGOperate clickOnNode:Node(@"Image", @"", @"", (PGElementRect){40, 100, 120, 60})], @[], NO);
            NSDictionary *end = Event(trace, @"action_end");
            Require([end[@"timing"][@"failure_phase"] isEqual:@"inject_gesture"], @"a second state-query exception must not erase the first unresolved execution failure");
            Require([end[@"app_state"] isEqual:@"unknown"] && [end[@"result"] isEqual:@"execution_failed"], @"both faults must leave a bounded failed action with unknown app state");
            Require([trace[@"failures"] integerValue] == 1 && PGTestTapCount == 1, @"compound faults must count the action once without repeating injection");
        });
        scenario(@"initial_state_exception_does_not_inject_an_unverified_action", ^{
            PGResetTestTransport(); PGTestFailStateRead = 1;
            NSDictionary *trace = Trace([PGOperate clickOnNode:Node(@"Image", @"", @"", (PGElementRect){40, 100, 120, 60})], @[], NO);
            Require(PGTestTapCount == 0 && [trace[@"result"] integerValue] == PGOperateResultExecutionFailed, @"unknown foreground ownership after query exception must not inject");
            Require(Event(trace, @"action_start").count > 0 && Event(trace, @"action_end").count > 0, @"an initial read exception needs bounded event evidence");
        });
        scenario(@"fast_snapshot_failure_is_not_labelled_slow_correction", ^{
            for(NSString *failure in @[@"snapshot unavailable", @""]) {
                PGResetTestTransport(); PGTestQueryMillis = 10; PGTestSnapshotFailure = failure;
                PGStepScreen *screen = [PGStepScreen new]; screen.nodes = @[];
                NSDictionary *trace = TraceCorrection([PGClockCorrector new], [PGOperate clickOnNode:Node(@"Image", @"", @"", (PGElementRect){40, 100, 120, 60})], screen);
                NSDictionary *end = Event(trace, @"action_prepare_end");
                Require([end[@"result"] isEqual:@"failed"], @"snapshot failure at 10ms is not a latency failure, even with an empty reason");
                Require([end[@"timing"][@"failure_phase"] isEqual:@"click_correction"], @"snapshot failure must retain its preparation boundary");
            }
        });
        scenario(@"correction_does_not_replace_a_named_target_with_the_control_at_its_old_point", ^{
            PGStepScreen *screen = [PGStepScreen new]; screen.screenSize = CGSizeMake(390, 844);
            PGElementNode *replacement = Node(@"Button", @"different.button", @"Different", (PGElementRect){40, 100, 120, 60});
            screen.nodes = @[replacement]; PGTestCoveringControl = replacement;
            PGOperate *operate = [PGOperate clickOnNode:replacement];
            operate.queryIdentifier = @"original.button"; operate.queryText = @"Original";
            PGClickCorrection *correction = [[PGClickCorrector new] correctOperate:operate application:[XCUIApplication new] screen:screen pixelNodes:@[] pixelSize:screen.screenSize];
            Require(correction.operate.act.length == 0, @"an unrelated control at the old point is not the intended target");
            Require([operate.queryIdentifier isEqual:@"original.button"], @"rejection must not change the source target identity");
        });
        scenario(@"correction_keeps_resolved_target_identity_for_the_next_observation", ^{
            PGStepScreen *screen = [PGStepScreen new]; screen.screenSize = CGSizeMake(390, 844);
            PGElementNode *control = Node(@"Button", @"stable.button", @"Continue reading", (PGElementRect){40, 100, 120, 60});
            screen.nodes = @[control]; PGTestCoveringControl = control;
            PGOperate *operate = [PGOperate clickOnNode:Node(@"Image", @"", @"", control.rect)];
            PGClickCorrection *correction = [[PGClickCorrector new] correctOperate:operate application:[XCUIApplication new] screen:screen pixelNodes:@[] pixelSize:screen.screenSize];
            Require([correction.operate.queryIdentifier isEqual:@"stable.button"] && [correction.operate.queryText isEqual:control.label], @"resolved identity must survive beyond the coordinate correction");
        });
        scenario(@"cancelled_coordinate_is_rejected_even_when_tree_is_retained", ^{
            PGResetTestTransport();
            PGStepScreen *screen = [PGStepScreen new]; screen.screenSize = CGSizeMake(390, 844);
            screen.nodes = @[Node(@"Button", @"other", @"Other", (PGElementRect){250, 600, 100, 50})];
            NSDictionary *trace = TraceCorrection([PGClockCorrector new], [PGOperate clickOnNode:Node(@"Image", @"", @"", (PGElementRect){40, 100, 120, 60})], screen);
            PGClickCorrection *correction = trace[@"correction"];
            Require(correction.corrected && correction.operate.act.length == 0, @"the observed tree should still be reusable after rejecting this click");
            Require([Event(trace, @"action_prepare_end")[@"result"] isEqual:@"rejected"], @"a reusable tree does not mean the click was corrected or injected");
        });
        scenario(@"feedback_pipeline_avoids_a_confirmed_dead_target_before_other_controls", ^{
            NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
            PGEventLog *log = [[PGEventLog alloc] initWithDirectory:directory];
            PGModel *model = [PGModel new]; model.skipRestart = YES;
            PGExplorationFeedback *feedback = [[PGExplorationFeedback alloc] initWithModel:model log:log];
            PGElementNode *dead = Node(@"Button", @"dead", @"No effect", (PGElementRect){40, 100, 120, 44});
            PGElementNode *other = Node(@"Button", @"other", @"Other", (PGElementRect){40, 240, 120, 44});
            PGTestElements = @[
                BindingElement(XCUIElementTypeButton, @"dead", @"No effect", CGRectMake(40, 100, 120, 44)),
                BindingElement(XCUIElementTypeButton, @"other", @"Other", CGRectMake(40, 240, 120, 44))];
            PGStepScreen *screen = [PGStepScreen new]; screen.nodes = @[dead, other]; screen.usePoints = YES; screen.activity = @"Example.Page";
            XCUIApplication *application = [XCUIApplication new]; application.state = XCUIApplicationStateRunningForeground;
            for(NSInteger attempt = 0; attempt < 3; attempt++) {
                [feedback beginStep]; [feedback observeScreen:screen];
                PGOperate *operate = [PGOperate clickOnNode:dead];
                Require([feedback prepareOperate:operate screen:screen] == PGTargetReadinessWait, @"new point action needs observation");
                [feedback finishStep]; [feedback beginStep]; [feedback observeScreen:screen];
                Require(feedback.pendingOperate == operate && [feedback prepareOperate:operate screen:screen] == PGTargetReadinessReady, @"pending plan must stay the same until ready");
                PGOperateResult result = [PGClockOperatePlayer traceOperate:operate nodes:screen.nodes inApp:application cases:nil log:log timeoutMillis:8000 resolveElement:YES screen:CGSizeMake(390, 844) policy:[[PGExecutionPolicy alloc] initWithAllowsRestart:YES]];
                [feedback noteExecution:operate result:result screen:screen]; [feedback finishStep];
            }
            [feedback beginStep]; [feedback observeScreen:screen];
            PGOperate *next = [model.selector operateForNodes:screen.nodes activity:screen.activity reward:0];
            Require([next.text isEqual:@"Other"], @"three confirmed no-progress results must leave other controls available");
            [model.selector operateForNodes:screen.nodes activity:screen.activity reward:0];
            [feedback finishStep];
            NSDictionary *counts = [log.anomalies fields][@"anomalies"];
            Require([counts[@"exploration_no_progress"] integerValue] == 3 && [counts[@"exploration_avoided_targets"] integerValue] == 1, @"outcomes count executed results; filtering repeated scoring is counted once per observation");
            Require([counts[@"target_readiness_waits"] integerValue] == 3 && [counts[@"target_readiness_ready"] integerValue] == 3 && PGTestTapCount == 3, @"waiting must not inject or count as another action");
            Require(counts[@"exploration_progress_observations"] == nil && [counts[@"hang_detected"] integerValue] == 0, @"no progress is not an app hang or inferred progress zero");
            NSLog(@"whitebox_exploration %@", [log.anomalies line]);
            [log finish]; [[NSFileManager defaultManager] removeItemAtPath:directory error:NULL];
        });
        scenario(@"feedback_boundary_drops_pending_plan_and_false_graph_transition", ^{
            PGModel *model = [PGModel new]; model.skipRestart = YES;
            PGExplorationFeedback *feedback = [[PGExplorationFeedback alloc] initWithModel:model log:nil];
            PGStepScreen *screen = [PGStepScreen new]; screen.nodes = @[Node(@"Button", @"first", @"First", (PGElementRect){40, 100, 120, 44})];
            screen.usePoints = YES; screen.activity = @"Example.First";
            [feedback beginStep]; [feedback observeScreen:screen];
            PGOperate *operate = [model operateForNodes:screen.nodes activity:screen.activity];
            Require([feedback prepareOperate:operate screen:screen] == PGTargetReadinessWait, @"no action has executed yet");
            [feedback finishStep];
            [feedback beginStep]; [feedback finishStep]; // Same path as a dedicated gate's early continue/finally.
            Require(feedback.pendingOperate == nil, @"a gate-only step must not preserve a queued ordinary tap");
            [feedback beginStep]; screen.activity = @"Example.Second";
            screen.nodes = @[Node(@"Button", @"second", @"Second", (PGElementRect){40, 100, 120, 44})];
            [feedback observeScreen:screen]; [model operateForNodes:screen.nodes activity:screen.activity];
            Require(model.graph.transitions.count == 0, @"a never executed plan cannot create a graph edge through a gate");
            [feedback interrupt]; [feedback finishStep];
        });
        scenario(@"feedback_execution_failure_does_not_create_an_outcome_or_graph_edge", ^{
            PGModel *model = [PGModel new]; model.skipRestart = YES;
            PGExplorationFeedback *feedback = [[PGExplorationFeedback alloc] initWithModel:model log:nil];
            PGStepScreen *screen = [PGStepScreen new]; screen.nodes = @[Node(@"Button", @"first", @"First", (PGElementRect){40, 100, 120, 44})];
            screen.usePoints = YES; screen.activity = @"Example.First";
            [feedback beginStep]; [feedback observeScreen:screen]; PGOperate *operate = [model operateForNodes:screen.nodes activity:screen.activity];
            [feedback noteExecution:operate result:PGOperateResultExecutionFailed screen:screen]; [feedback finishStep];
            [feedback beginStep]; [feedback observeScreen:screen]; [model operateForNodes:screen.nodes activity:screen.activity];
            Require(model.graph.transitions.count == 0, @"failed executions must not become learned edges");
            Require(model.selector.nodeEligibility(screen.nodes.firstObject), @"execution failure must not become confirmed no-progress history");
            [feedback interrupt]; [feedback finishStep];
        });
        scenario(@"system_photos_onboarding_is_isolated_before_ordinary_selection", ^{
            PGOutsideGate *gate = [PGOutsideGate new];
            PGStepScreen *screen = ExcursionScreen(@[
                Node(@"Image", @"PickerOnboardingHeaderViewIcon", @"", (PGElementRect){32, 134, 38, 38}),
                Node(@"Button", @"", @"好", (PGElementRect){30, 760, 330, 60})], @"Example.Target", 901);
            PGOverlayDecision *decision = [gate decisionForScreen:screen];
            Require(decision.action != PGOverlayActionNone, @"system photos onboarding reached the ordinary model despite a platform identifier");
            Require(decision.action == PGOverlayActionForeground && screen.outside,
                    @"system picker must use the existing bounded outside-return path, not click its content or acknowledgement");
        });
        scenario(@"system_picker_evidence_is_visible_platform_identity_not_app_copy", ^{
            for(NSString *label in @[@"照片", @"Photos", @"Galerie", @"Choose photo", @"PickerOnboardingHeaderViewIcon"])
            {
                PGElementNode *node = Node(@"Button", @"app.photoPicker", label, (PGElementRect){20, 100, 160, 44});
                Require(![PGSystemPicker photosPickerInNodes:@[node] activity:@"Example.PhotoPicker"], @"ordinary app content was misclassified as a system owner");
            }
            PGElementNode *hidden = Node(@"Image", @"PickerOnboardingHeaderViewIcon", @"", (PGElementRect){20, 100, 44, 44});
            hidden.visible = NO;
            Require(![PGSystemPicker photosPickerInNodes:@[hidden] activity:@"Example.Page"], @"a hidden cached platform marker blocked business exploration");
        });
        scenario(@"system_picker_controller_and_nested_platform_identifiers_are_shared", ^{
            for(NSString *activity in @[@"PHPickerViewController", @"PhotosUI.PUPhotoPickerRemoteViewController", @"com.apple.PhotosUI.Picker", @"Peregrine.SystemPhotosPicker"])
                Require([PGSystemPicker photosPickerInNodes:@[] activity:activity], @"known platform controller ownership was missed");
            PGElementNode *root = Node(@"Other", @"", @"", (PGElementRect){0, 0, 390, 844});
            root.children = @[Node(@"Image", @"PickerOnboardingHeaderViewIcon", @"localized", (PGElementRect){20, 100, 44, 44})];
            Require([PGSystemPicker photosPickerInNodes:@[root] activity:@"Example.Target"], @"nested platform ownership evidence was lost");
        });
        scenario(@"system_picker_does_not_change_share_close_or_ordinary_content", ^{
            PGOutsideGate *gate = [PGOutsideGate new];
            PGStepScreen *business = ExcursionHome();
            Require([gate decisionForScreen:business].action == PGOverlayActionNone && !business.outside, @"ordinary business entered outside recovery");
            PGStepScreen *share = ExcursionScreen(@[Node(@"Button", @"UIActivity.Cancel", @"Cancel", (PGElementRect){20, 700, 160, 44})], @"UIActivityViewController", 903);
            PGOverlayDecision *decision = [gate decisionForScreen:share];
            Require(decision.action == PGOverlayActionOperate && [decision.operate.text isEqual:@"Cancel"], @"existing share dismissal priority changed");
        });
        scenario(@"system_picker_policy_rejects_ordinary_action_after_fallback_gate", ^{
            PGOutsideGate *gate = [PGOutsideGate new];
            PGElementNode *icon = Node(@"Image", @"PickerOnboardingHeaderViewIcon", @"", (PGElementRect){32, 134, 38, 38});
            PGStepScreen *screen = ExcursionScreen(@[icon], @"Example.Target", 904);
            PGExecutionPolicy *policy = [[PGExecutionPolicy alloc] initWithAllowsRestart:NO];
            [policy observeDecision:[gate decisionForScreen:screen] scene:@"outside"];
            NSDictionary *trace = TraceWithPolicy([PGOperate clickOnNode:icon], screen.nodes, NO, policy);
            Require([trace[@"result"] integerValue] == PGOperateResultSkipped && PGTestTapCount == 0, @"system picker content borrowed an ordinary execution permit");
        });
        scenario(@"feedback_image_gate_round_trip_cools_only_the_executed_entry", ^{
            NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
            PGEventLog *log = [[PGEventLog alloc] initWithDirectory:directory];
            @try
            {
                PGModel *model = [PGModel new];
                PGExplorationFeedback *feedback = [[PGExplorationFeedback alloc] initWithModel:model log:log];
                PGStepScreen *home = ExcursionHome(); PGImageGate *gate = [PGImageGate new];
                PGOperate *entry = PrepareExcursionEntry(feedback, model, home, YES);
                Require(PGTestTapCount == 1, @"ordinary origin must actually execute once");
                PGOverlayDecision *close = FeedbackImageStep(feedback, gate, ExcursionPreview());
                Require(close.action == PGOverlayActionOperate && [close.operate.act isEqual:@"CLICK"] &&
                        [close.operate.text isEqual:@"Close"] && [close.outcomeScene isEqual:@"image_preview"],
                        @"production image gate must choose its dedicated close and explicit outcome scene");
                Require(PGTestTapCount == 2 && model.graph.states.count == 1 && model.graph.transitions.count == 0,
                        @"dedicated close executes without observing the protected tree in the graph");
                Require([model.selector reuseRewardForNodes:home.nodes stateVisits:1] == 0 &&
                        ![model.selector.reuseModel containsAction:entry.actionID], @"gate discard must not reward or persist a protected arrival");
                FeedbackImageReturn(feedback, gate, home);
                Require(PGTestTapCount == 2 && !model.selector.nodeEligibility(home.nodes[0]) && model.selector.nodeEligibility(home.nodes[1]),
                        @"the empty hold cannot execute; only the successful entry cools on the same-page return");
                for(NSInteger query = 0; query < 64; query++)
                {
                    Require(!model.selector.nodeEligibility(home.nodes[0]), @"repeated filtering in one observation must keep the same entry cooled");
                    Require([model.selector cornerOperateForNodes:home.nodes activity:home.activity] == nil,
                            @"the actual corner fallback must honor the same cooldown without counting another avoid");
                }
                [feedback beginStep];
                PGOperate *next = [model operateForNodes:home.nodes activity:home.activity];
                Require([next.text isEqual:@"Other destination"] && model.graph.transitions.count == 0 && model.graph.states.count == 1,
                        @"actual model/selector must select another entry without a fabricated return edge");
                Require(![model.selector.reuseModel containsAction:entry.actionID], @"return must not learn the entry as a new activity arrival");
                [feedback interrupt]; [feedback finishStep];
                NSArray *returns = ExcursionEvents(log, @"protected_return");
                Require(returns.count == 1 && [returns[0][@"scene"] isEqual:@"image_preview"] &&
                        [returns[0][@"cooldown_observations"] integerValue] == 8, @"one real excursion must record one eight-observation protected return");
                Require(ExcursionEvents(log, @"observed_progress").count == 0 && ExcursionEvents(log, @"no_progress").count == 0,
                        @"entering/closing protected UI must not become ordinary progress or no-progress");
                NSDictionary *counts = [log.anomalies fields][@"anomalies"];
                Require([counts[@"exploration_protected_entries"] integerValue] == 1 && [counts[@"exploration_protected_returns"] integerValue] == 1 &&
                        [counts[@"exploration_protected_avoided"] integerValue] == 1 && [counts[@"exploration_avoided_targets"] integerValue] == 1,
                        @"one successful return and repeated same-observation queries must aggregate exactly once");
                Require(counts[@"exploration_progress_observations"] == nil, @"protected return must leave ordinary progress absent");
                NSLog(@"whitebox_protected_outcome %@", [log.anomalies line]);
            }
            @finally { [log finish]; [[NSFileManager defaultManager] removeItemAtPath:directory error:NULL]; }
        });
        scenario(@"feedback_image_unknown_logo_hold_interrupts_the_protected_origin", ^{
            NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
            PGEventLog *log = [[PGEventLog alloc] initWithDirectory:directory];
            @try
            {
                PGModel *model = [PGModel new];
                PGExplorationFeedback *feedback = [[PGExplorationFeedback alloc] initWithModel:model log:log];
                PGStepScreen *home = ExcursionHome(); PGImageGate *gate = [PGImageGate new];
                PrepareExcursionEntry(feedback, model, home, YES);
                PGOverlayDecision *close = FeedbackImageStep(feedback, gate, ExcursionPreview());
                Require([close.outcomeScene isEqual:@"image_preview"] && PGTestTapCount == 2,
                        @"successful ordinary entry and dedicated image close must establish the real active gate");
                PGStepScreen *logo = ExcursionScreen(@[Node(@"Image", @"", @"Logo", (PGElementRect){150, 300, 77, 77})], @"Example.Unknown", 303);
                Require([[PGImageGate new] decisionForScreen:logo application:(id)[NSObject new]].action == PGOverlayActionNone,
                        @"Logo-only fixture must not independently classify as a preview");
                PGOverlayDecision *unknown = FeedbackImageStep(feedback, gate, logo);
                Require(unknown.action == PGOverlayActionOperate && unknown.operate.act.length == 0,
                        @"active gate must hold an unknown nonbusiness frame without injecting an action");
                FeedbackImageReturn(feedback, gate, home);
                NSUInteger returns = ExcursionEvents(log, @"protected_return").count;
                BOOL eligible = model.selector.nodeEligibility(home.nodes[0]);
                NSLog(@"whitebox_protected_unknown scene=%@ returns=%lu cooled=%@ %@", unknown.outcomeScene ?: @"nil",
                      (unsigned long)returns, eligible ? @"NO" : @"YES", [log.anomalies line]);
                Require(unknown.outcomeScene == nil && returns == 0 && eligible,
                        [NSString stringWithFormat:@"unknown Logo hold must clear scene and break return/cooldown: scene=%@ returns=%lu cooled=%@",
                         unknown.outcomeScene ?: @"nil", (unsigned long)returns, eligible ? @"NO" : @"YES"]);
                Require(ExcursionEvents(log, @"observed_progress").count == 0 && PGTestTapCount == 2,
                        @"unknown waiting and the later business return must not execute or claim ordinary progress");
            }
            @finally { [log finish]; [[NSFileManager defaultManager] removeItemAtPath:directory error:NULL]; }
        });
        scenario(@"overlay_missing_detection_wait_is_not_trusted_outcome_evidence", ^{
            PGOverlayGate *gate = [PGOverlayGate new];
            PGOverlayDecision *present = Decide(gate, @[Node(@"Button", @"subscribe", @"Subscribe $9.99", (PGElementRect){40, 650, 300, 50}), Node(@"Button", @"back", @"Back", (PGElementRect){10, 60, 40, 40})], 1);
            Require([present.outcomeScene isEqual:@"paywall"], @"positive detector evidence was lost");
            PGOverlayDecision *missing = Decide(gate, @[Node(@"Image", @"launch.logo", @"", (PGElementRect){150, 300, 77, 77})], 2);
            Require(missing.action == PGOverlayActionOperate && missing.operate.act.length == 0, @"absence must retain the existing dedicated wait");
            Require(missing.outcomeScene == nil, @"missing overlay detection must not carry trusted scene evidence across unknown transitions");
        });
        scenario(@"feedback_protected_cooldown_queries_and_corner_use_real_eligibility", ^{
            PGModel *model = [PGModel new];
            PGExplorationFeedback *feedback = [[PGExplorationFeedback alloc] initWithModel:model log:nil];
            PGStepScreen *home = ExcursionHome(); PGImageGate *gate = [PGImageGate new];
            PrepareExcursionEntry(feedback, model, home, YES);
            FeedbackImageStep(feedback, gate, ExcursionPreview()); FeedbackImageReturn(feedback, gate, home);
            for(NSInteger query = 0; query < 64; query++)
            {
                Require(!model.selector.nodeEligibility(home.nodes[0]), @"eligibility queries must not spend ordinary-observation cooldown");
                [model.selector reuseRewardForNodes:home.nodes stateVisits:1];
                Require([model.selector cornerOperateForNodes:home.nodes activity:home.activity] == nil,
                        @"corner fallback must not click the cooled entry, even after repeated scoring");
                PGOperate *other = [model.selector operateForNodes:home.nodes activity:home.activity reward:0];
                Require([other.text isEqual:@"Other destination"], @"repeated selector queries leave the other ordinary control available");
            }
            model.selector.target = @"preview.entry";
            Require([[model.selector operateForNodes:home.nodes activity:home.activity reward:0].act isEqual:@"BACK"],
                    @"a fully cooled target set must retain the ordinary BACK fallback");
            model.selector.target = nil;
            for(NSInteger observation = 1; observation <= 8; observation++)
            {
                [feedback beginStep]; [feedback observeScreen:home];
                Require(model.selector.nodeEligibility(home.nodes[0]) == (observation == 8),
                        @"cooldown expires only after eight new ordinary observations");
                [feedback finishStep];
            }
            Require([[model.selector cornerOperateForNodes:home.nodes activity:home.activity].text isEqual:@"Open preview"],
                    @"the same corner remains selectable after finite cooldown");
            Require(PGTestTapCount == 2, @"scoring, selection and waiting must not inject more actions");
        });
        for(NSString *boundary in @[@"gate_failure", @"restart", @"foreground", @"nil_metadata", @"remote_interrupt", @"case_interrupt", @"outside_interrupt", @"ready_unexecuted", @"ordinary_failure"])
        {
            scenario([@"feedback_protected_origin_is_dropped_on_" stringByAppendingString:boundary], ^{
                PGResetTestTransport();
                NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
                PGEventLog *log = [[PGEventLog alloc] initWithDirectory:directory];
                @try
                {
                    PGModel *model = [PGModel new];
                    PGExplorationFeedback *feedback = [[PGExplorationFeedback alloc] initWithModel:model log:log];
                    PGStepScreen *home = ExcursionHome(); PGStepScreen *preview = ExcursionPreview(); PGImageGate *gate = [PGImageGate new];
                    if([boundary isEqual:@"ordinary_failure"]) PGTestInjectionFailures = 1;
                    PrepareExcursionEntry(feedback, model, home, ![boundary isEqual:@"ready_unexecuted"]);
                    if([boundary isEqual:@"ready_unexecuted"]) Require(PGTestTapCount == 0, @"readiness alone is not an executed entry");
                    if([boundary isEqual:@"nil_metadata"] || [boundary isEqual:@"restart"] || [boundary isEqual:@"gate_failure"])
                    {
                        [feedback beginStep];
                        PGOverlayDecision *decision = [gate decisionForScreen:preview application:(id)[NSObject new]];
                        if([boundary isEqual:@"nil_metadata"]) decision.outcomeScene = nil;
                        else if([boundary isEqual:@"restart"]) decision.operate = [PGOperate restartWithSource:@"protected_fixture"];
                        else PGTestInjectionFailures = 1;
                        [feedback observeProtectedDecision:decision];
                        PGExecutionPolicy *policy = [[PGExecutionPolicy alloc] initWithAllowsRestart:YES];
                        [policy observeDecision:decision scene:@"image"];
                        PGOperateResult result = [TraceWithPolicy(decision.operate, preview.nodes, NO, policy)[@"result"] integerValue];
                        Require(result == ([boundary isEqual:@"gate_failure"] ? PGOperateResultExecutionFailed : PGOperateResultSuccess),
                                @"boundary action must reach its actual success or injection-failure result");
                        [feedback noteProtectedExecution:decision.operate result:result]; [feedback finishStep];
                    }
                    else
                    {
                        FeedbackImageStep(feedback, gate, preview);
                    }
                    if([boundary isEqual:@"foreground"])
                    {
                        FeedbackImageStep(feedback, gate, preview);
                        Require(FeedbackImageStep(feedback, gate, preview).action == PGOverlayActionForeground,
                                @"actual preview exhaustion must cross the Foreground interruption");
                    }
                    if([boundary hasSuffix:@"_interrupt"])
                    {
                        [feedback beginStep]; [feedback interrupt]; [feedback finishStep];
                    }
                    FeedbackImageReturn(feedback, gate, home);
                    Require(model.selector.nodeEligibility(home.nodes[0]) && model.selector.nodeEligibility(home.nodes[1]),
                            @"interrupted, failed or unexecuted origins must not create entry cooldown");
                    Require(ExcursionEvents(log, @"protected_return").count == 0 && ExcursionEvents(log, @"observed_progress").count == 0,
                            @"a boundary cannot settle a protected return or ordinary progress");
                    [model operateForNodes:home.nodes activity:home.activity];
                    Require(model.graph.transitions.count == 0, @"a boundary cannot bridge an ordinary edge through the protected scene");
                }
                @finally { [log finish]; [[NSFileManager defaultManager] removeItemAtPath:directory error:NULL]; }
            });
        }
        scenario(@"feedback_unreadable_form_hold_has_no_trusted_scene_or_return", ^{
            PGModel *model = [PGModel new];
            PGExplorationFeedback *feedback = [[PGExplorationFeedback alloc] initWithModel:model log:nil];
            PGStepScreen *home = ExcursionHome(); PrepareExcursionEntry(feedback, model, home, YES);
            PGOverlayGate *gate = [PGOverlayGate new];
            [feedback beginStep];
            PGOverlayDecision *form = Decide(gate, Form(@"answer", NO), 1);
            Require([form.outcomeScene isEqual:@"form"], @"readable production form decision must name its scene");
            [feedback observeProtectedDecision:form]; [feedback finishStep];
            PGHostStepSnapshotNodes = @[]; PGTestSnapshotFailure = @"unreadable";
            @try
            {
                PGStepScreen *pixels = ExcursionScreen(@[Node(@"Image", @"", @"", (PGElementRect){30, 120, 900, 900})], @"Example.Form", 2);
                pixels.usePoints = NO;
                [feedback beginStep];
                PGOverlayDecision *unknown = [gate decisionForScreen:pixels application:(id)[NSObject new]];
                Require(unknown.action == PGOverlayActionOperate && unknown.operate.act.length == 0 && unknown.outcomeScene == nil,
                        @"an unreadable form hold must not reuse trusted form metadata");
                [feedback observeProtectedDecision:unknown]; [feedback finishStep];
            }
            @finally { PGHostStepSnapshotNodes = nil; PGTestSnapshotFailure = nil; }
            [feedback beginStep]; [feedback observeScreen:home];
            Require(model.selector.nodeEligibility(home.nodes[0]), @"unreadable form evidence must break the pending return");
            [feedback finishStep];
        });
        scenario(@"pending_point_target_cannot_bypass_readiness_when_semantic_source_is_lost", ^{
            PGExplorationFeedback *feedback = [[PGExplorationFeedback alloc] initWithModel:[PGModel new] log:nil];
            PGStepScreen *screen = [PGStepScreen new]; screen.nodes = @[Node(@"Button", @"play", @"Play", (PGElementRect){40, 100, 120, 44})];
            screen.usePoints = YES; screen.activity = @"Example.Page";
            [feedback beginStep]; [feedback observeScreen:screen]; PGOperate *operate = [PGOperate clickOnNode:screen.nodes.firstObject];
            [feedback prepareOperate:operate screen:screen]; [feedback finishStep];
            [feedback beginStep]; screen.usePoints = NO;
            screen.nodes = @[Node(@"Image", @"", @"", (PGElementRect){120, 300, 360, 132})];
            [feedback observeScreen:screen];
            Require([feedback prepareOperate:operate screen:screen] == PGTargetReadinessCancelled && feedback.pendingOperate == nil, @"source loss cannot turn an unconfirmed point-space plan into an immediately executable pixel guess");
            [feedback finishStep];
        });
        scenario(@"pixel_only_fallback_keeps_its_attempt_budget_without_claiming_no_progress", ^{
            NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
            PGEventLog *log = [[PGEventLog alloc] initWithDirectory:directory];
            PGExplorationFeedback *feedback = [[PGExplorationFeedback alloc] initWithModel:[PGModel new] log:log];
            PGStepScreen *screen = [PGStepScreen new]; screen.usePoints = NO; screen.activity = @"Example.Visual";
            screen.nodes = @[Node(@"Image", @"", @"", (PGElementRect){120, 300, 360, 132})];
            for(NSInteger attempt = 0; attempt < 3; attempt++) {
                [feedback beginStep]; [feedback observeScreen:screen];
                PGOperate *operate = [PGOperate clickOnNode:screen.nodes.firstObject]; operate.actionID = @"visual-target";
                operate.act = @[@"CLICK", @"DOUBLE_TAP", @"LONG_PRESS"][attempt];
                PGOperate *guarded = [feedback guardVisualOperate:operate screen:screen signature:@"visual-page"];
                Require([guarded.act isEqual:attempt == 2 ? @"BACK" : operate.act], @"pixel-only fallback must retain the old third-attempt BACK budget");
                [feedback noteExecution:guarded result:PGOperateResultSuccess screen:screen]; [feedback finishStep];
            }
            NSDictionary *counts = [log.anomalies fields][@"anomalies"];
            Require([counts[@"repeated_action"] integerValue] == 1 && counts[@"exploration_no_progress"] == nil, @"attempt suppression is not confirmed semantic no-progress");
            [log finish]; [[NSFileManager defaultManager] removeItemAtPath:directory error:NULL];
        });
        scenario(@"visual_attempt_budget_keeps_page_and_target_boundaries", ^{
            PGVisualAttemptGuard *guard = [PGVisualAttemptGuard new];
            PGOperate *operate = [PGOperate clickOnNode:Node(@"Image", @"", @"", (PGElementRect){40, 100, 120, 44})]; operate.actionID = @"one";
            Require(![guard shouldBackBeforeOperate:operate page:@"Page.One" fingerprint:1], @"first attempt remains allowed");
            Require(![guard shouldBackBeforeOperate:operate page:@"Page.One" fingerprint:2], @"same semantic page ignores animated pixels");
            operate.actionID = @"two";
            Require(![guard shouldBackBeforeOperate:operate page:@"Page.One" fingerprint:3], @"different targets have separate budgets");
            operate.actionID = @"one";
            Require([guard shouldBackBeforeOperate:operate page:@"Page.One" fingerprint:4], @"third attempt is suppressed");
            Require(![guard shouldBackBeforeOperate:operate page:@"Page.Two" fingerprint:4], @"different page receives the original budget");
        });
        scenario(@"overflow_detail_limit_does_not_drop_formal_outcome_counts", ^{
            PGAnomalyTrail *trail = [PGAnomalyTrail new];
            for(NSInteger index = 0; index < 64; index++)
                [trail noteEvent:@{@"event_type": @"exploration_outcome", @"stage": @"avoided"}];
            [trail noteEvent:@{@"event_type": @"exploration_outcome", @"stage": @"buffer_overflow",
                              @"dropped_counts": @{@"avoided": @36, @"no_progress": @3, @"unknown": @999}}];
            NSDictionary *counts = [trail fields][@"anomalies"];
            Require([counts[@"exploration_avoided_targets"] integerValue] == 100 && [counts[@"exploration_no_progress"] integerValue] == 3, @"evicted event details must still contribute exactly once to formal counters");
            Require(counts[@"exploration_progress_observations"] == nil && counts[@"unknown"] == nil, @"overflow must not infer unsupported counters");
        });
        scenario(@"selector_preserves_its_back_fallback_when_every_target_is_filtered", ^{
            PGOperateSelector *selector = [PGOperateSelector new];
            selector.nodeEligibility = ^BOOL(PGElementNode *node) { return NO; };
            PGOperate *operate = [selector operateForNodes:@[Node(@"Button", @"first", @"First", (PGElementRect){40, 100, 120, 44})] activity:@"Example.Page" reward:0];
            Require([operate.act isEqual:@"BACK"], @"exhausted targets should use the selector's normal fallback");
        });
        scenario(@"native_rating_prompt_defers_without_selecting_a_deselected_star", ^{
            NSMutableArray *nodes = [NSMutableArray arrayWithArray:@[
                Node(@"StaticText", @"", @"喜欢 Example 吗？", (PGElementRect){70, 410, 260, 24}),
                Node(@"StaticText", @"", @"轻点星形以在 App Store 中评分。", (PGElementRect){70, 440, 260, 24})]];
            for(NSInteger star = 1; star <= 5; star++)
                [nodes addObject:Node(@"Button", @"", [NSString stringWithFormat:@"已取消选择%ld颗星", (long)star], (PGElementRect){92 + (star - 1) * 44, 498, 26, 24})];
            [nodes addObject:Node(@"Button", @"", @"以后", (PGElementRect){50, 540, 300, 44})];
            PGOverlayDecision *decision = Decide([PGOverlayGate new], nodes, 1);
            Require(decision.action == PGOverlayActionOperate && [decision.operate.act isEqual:@"CLICK"] &&
                    [decision.operate.text isEqual:@"以后"], @"rating selection state is not a Cancel button; defer the review prompt");
        });
        scenario(@"screenshot_review_is_protected_on_its_first_frame_and_uses_point_coordinates", ^{
            PGResetTestTransport();
            NSMutableArray *nodes = [NSMutableArray arrayWithObject:Node(@"StaticText", @"", @"App Store", (PGElementRect){50, 100, 200, 20})];
            for(NSInteger star = 1; star <= 5; star++) [nodes addObject:Node(@"Button", @"", [NSString stringWithFormat:@"%ld stars, deselected", (long)star], (PGElementRect){40 + star * 35, 200, 26, 24})];
            [nodes addObject:Node(@"Button", @"", @"Not Now", (PGElementRect){50, 250, 280, 44})];
            PGHostStepSnapshotNodes = nodes;
            @try
            {
                PGStepScreen *screen = [PGStepScreen new]; screen.screenSize = CGSizeMake(390, 844); screen.pixelSize = CGSizeMake(1170, 2532);
                screen.fingerprint = 1; screen.usePoints = NO; screen.nodes = @[Node(@"Image", @"", @"", (PGElementRect){270, 600, 90, 90})];
                PGOverlayDecision *decision = [[PGOverlayGate new] decisionForScreen:screen application:(id)[NSObject new]];
                Require(decision.action == PGOverlayActionOperate && [decision.operate.text isEqual:@"Not Now"], @"first-frame pixel candidates must not explore a rating prompt");
                Require(decision.operate.rect.left == 50 && decision.operate.rect.top == 250, @"a borrowed point-space exit must not be scaled as screenshot pixels");
            }
            @finally { PGHostStepSnapshotNodes = nil; }
        });
        scenario(@"floating_debug_exclusion_tracks_current_bounds_and_preserves_business_controls", ^{
            PGElementExclusion *exclusion = [[PGElementExclusion alloc] initWithNames:@[@"BCDebuggerLogo", @"BCTrackingDebuggerTracking"]];
            PGElementNode *logo = Node(@"Image", @"BCDebuggerLogo", @"", (PGElementRect){0, 200, 50, 50});
            PGElementNode *pixel = Node(@"Image", @"", @"", (PGElementRect){10, 210, 20, 20});
            PGElementNode *business = Node(@"Button", @"identify", @"Identify", (PGElementRect){100, 600, 160, 44});
            NSArray *nodes = @[logo, pixel, business];
            NSArray *kept = [exclusion nodes:nodes clearOfCovers:[exclusion coversInNodes:nodes]];
            Require(kept.count == 1 && kept.firstObject == business, @"the logo and its pixel alias must be excluded before selection");
            logo.rect = (PGElementRect){330, 600, 50, 50};
            kept = [exclusion nodes:nodes clearOfCovers:[exclusion coversInNodes:nodes]];
            Require([kept containsObject:pixel] && [kept containsObject:business] && ![kept containsObject:logo], @"dragging the floating entry must not leave its old region excluded");
            PGOperateSelector *selector = [PGOperateSelector new];
            PGOperate *operate = [selector operateForNodes:@[business] activity:@"Example.Home" reward:0];
            Require([operate.text isEqual:@"Identify"], @"ordinary business controls remain selectable");
        });
        scenario(@"floating_exclusion_matches_exact_names_and_drops_excluded_subtrees", ^{
            PGElementExclusion *exclusion = [[PGElementExclusion alloc] initWithNames:@[@"BCDebuggerLogo"]];
            PGElementNode *logo = Node(@"Other", @"", @"BCDebuggerLogo", (PGElementRect){0, 200, 50, 50});
            logo.children = @[Node(@"Button", @"nested", @"Open", (PGElementRect){0, 200, 30, 30})];
            PGElementNode *similar = Node(@"Button", @"BCDebuggerLogoHelp", @"Help", (PGElementRect){100, 200, 90, 44});
            NSArray *kept = [exclusion nodes:@[logo, similar] clearOfCovers:@[logo]];
            Require(kept.count == 1 && kept.firstObject == similar, @"exclude an identified subtree, not every control with a similar word");
            Require([exclusion nodes:@[similar] clearOfCovers:[exclusion coversInNodes:@[similar]]].count == 1, @"a missing floating entry must not exclude an arbitrary fixed region");
        });
        scenario(@"review_prompt_multilingual_deferrals_are_exact_and_rating_is_never_an_exit", ^{
            for(NSArray *pair in @[@[@"已取消选择%ld颗星", @"以后"], @[@"%ld stars, deselected", @"Not Now"],
                                  @[@"%ld estrellas", @"Más tarde"], @[@"%ld estrelas", @"Cancelar"],
                                  @[@"%ld étoiles", @"Plus tard"], @[@"%ld Sterne", @"Später"],
                                  @[@"%ldつ星", @"後で"], @[@"별 %ld개", @"나중에"],
                                  @[@"%ld stelle", @"Non ora"], @[@"%ld звезд", @"Позже"],
                                  @[@"%ld نجوم", @"ليس الآن"], @[@"%ld bintang", @"Nanti"],
                                  @[@"%ld yıldız", @"Daha sonra"], @[@"%ld sao", @"Để sau"],
                                  @[@"%ld ดาว", @"ภายหลัง"], @[@"%ld सितारे", @"बाद में"]])
            {
                NSMutableArray *nodes = [NSMutableArray arrayWithObject:Node(@"StaticText", @"", @"App Store", (PGElementRect){50, 100, 200, 20})];
                for(NSInteger star = 1; star <= 5; star++) [nodes addObject:Node(@"Button", @"", [NSString stringWithFormat:pair[0], (long)star], (PGElementRect){40 + star * 35, 200, 26, 24})];
                [nodes addObject:Node(@"Button", @"", pair[1], (PGElementRect){50, 250, 280, 44})];
                PGOperate *operate = [[PGReviewPrompt new] operateForNodes:nodes activity:@"Example.Page" allowsRestart:YES];
                Require([operate.act isEqual:@"CLICK"] && [operate.text isEqual:pair[1]], [NSString stringWithFormat:@"review prompt must defer: %@", pair[1]]);
            }
        });
        scenario(@"review_without_safe_exit_has_a_finite_non_rating_recovery", ^{
            NSMutableArray *nodes = [NSMutableArray arrayWithObject:Node(@"StaticText", @"", @"App Store", (PGElementRect){50, 100, 200, 20})];
            for(NSInteger star = 1; star <= 5; star++) [nodes addObject:Node(@"Button", @"", [NSString stringWithFormat:@"%ld stars, deselected", (long)star], (PGElementRect){40 + star * 35, 200, 26, 24})];
            for(NSNumber *restart in @[@YES, @NO])
            {
                PGReviewPrompt *prompt = [PGReviewPrompt new]; NSUInteger restarts = 0;
                for(NSInteger index = 0; index < 12; index++)
                {
                    PGOperate *operate = [prompt operateForNodes:nodes activity:@"Example.Page" allowsRestart:restart.boolValue];
                    Require(operate != nil && ![operate.act isEqual:@"CLICK"], @"missing Later must never fall back to a rating button");
                    if([operate.act isEqual:@"RESTART"]) restarts++;
                    if(index > 4) Require([operate.act isEqual:@"WAIT"], @"an unclosable review prompt must not restart indefinitely");
                }
                Require(restarts == (restart.boolValue ? 1 : 0), @"restart policy and finite budget must both hold");
            }
            Require([[PGReviewPrompt new] operateForNodes:@[nodes.firstObject] activity:@"Example.Page" allowsRestart:YES] == nil, @"mentioning App Store alone is not a review prompt");
        });
        scenario(@"ordinary_selector_never_chooses_destructive_entries_in_any_app", ^{
            for(NSString *label in @[@"Delete account", @"注销", @"حذف", @"settings_deleteaccount", @"menu.removeAccountButton", @"logout", @"settings_delete_account"])
            {
                PGElementNode *danger = Node(@"Button", label, label, (PGElementRect){30, 100, 180, 44});
                PGElementNode *safe = Node(@"Button", @"ordinary", @"Other", (PGElementRect){30, 240, 180, 44});
                Require(![PGActionFilter includeNode:danger kind:PGActionFilterEnabled visits:0], @"shared filter must reject destructive controls, including generic asset identifiers");
                PGOperate *selected = [[PGOperateSelector new] operateForNodes:@[danger, safe] activity:@"Unseen.Application" reward:0];
                Require([selected.text isEqual:@"Other"], @"other business entries must stay available");
            }
        });
        scenario(@"execution_boundary_blocks_destructive_point_and_semantic_commands", ^{
            for(NSNumber *resolve in @[@NO, @YES]) {
                PGResetTestTransport();
                PGElementNode *danger = Node(@"Image", @"settings_deleteaccount", @"settings_deleteaccount", (PGElementRect){34, 717, 21, 21});
                NSDictionary *trace = Trace([PGOperate clickOnNode:danger], @[danger], resolve.boolValue);
                Require(PGTestTapCount == 0 && [trace[@"result"] integerValue] == PGOperateResultSkipped && [Event(trace, @"action_blocked")[@"reason"] isEqual:@"destructive_target"], @"bypassing selector or using coordinates cannot inject a known destructive target");
                Require([trace[@"anomalies"][@"anomalies"][@"blocked_destructive"] integerValue] == 1, @"blocked plans must be explicitly measurable");
            }
        });
        scenario(@"execution_boundary_blocks_background_gestures_but_keeps_restart_available", ^{
            NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
            PGEventLog *log = [[PGEventLog alloc] initWithDirectory:directory];
            XCUIApplication *application = [XCUIApplication new]; application.state = XCUIApplicationStateRunningBackground;
            PGElementNode *node = Node(@"Button", @"safe", @"Other", (PGElementRect){40, 100, 120, 44});
            PGOperateResult result = [PGClockOperatePlayer traceOperate:[PGOperate clickOnNode:node] nodes:@[node] inApp:application cases:nil log:log timeoutMillis:8000 resolveElement:NO screen:CGSizeMake(390, 844) policy:[[PGExecutionPolicy alloc] initWithAllowsRestart:YES]];
            Require(PGTestTapCount == 0 && result == PGOperateResultSkipped, @"loss of foreground ownership at the final boundary must not inject a tap");
            result = [PGClockOperatePlayer traceOperate:[PGOperate restartWithSource:@"whitebox"] nodes:@[] inApp:application cases:nil log:log timeoutMillis:8000 resolveElement:NO screen:CGSizeMake(390, 844) policy:[[PGExecutionPolicy alloc] initWithAllowsRestart:YES]];
            Require(PGTestTerminateCount == 1 && PGTestLaunchCount == 1 && result == PGOperateResultSuccess, @"intentional lifecycle recovery remains available when app is not foreground");
            [log finish]; [[NSFileManager defaultManager] removeItemAtPath:directory error:NULL];
        });
        scenario(@"protected_permit_cannot_be_borrowed_by_remote_or_case_commands", ^{
            for(NSString *act in @[@"CLICK", @"TYPE", @"SCHEMA", @"START", @"TERMINATE", @"HOME", @"RESTART", @"BACK"]) {
                PGExecutionPolicy *policy = [[PGExecutionPolicy alloc] initWithAllowsRestart:YES];
                PGOverlayDecision *decision = [PGOverlayDecision new]; decision.action = PGOverlayActionOperate;
                decision.operate = [PGOperate clickOnNode:Node(@"Button", @"close", @"Close", (PGElementRect){10, 60, 40, 40})];
                [policy observeDecision:decision scene:@"ad"];
                PGOperate *command = [PGOperate operateFromDictionary:@{@"act": act, @"pos": @[@10, @60, @40, @40], @"scene": @"ad", @"permit": @YES}];
                NSDictionary *trace = TraceWithPolicy(command, @[], NO, policy);
                if([act isEqual:@"CLICK"]) NSLog(@"whitebox_permission_protected %@", trace[@"summary"]);
                Require([trace[@"result"] integerValue] == PGOperateResultSkipped && [Event(trace, @"action_blocked")[@"reason"] isEqual:@"protected_scene"], @"remote/case action content and forged metadata cannot grant protected permission");
                Require(policy.protectedScene && PGTestTapCount == 0 && PGTestTerminateCount == 0 && PGTestLaunchCount == 0, @"denial retains protection without injecting UI or lifecycle commands");
            }
        });
        scenario(@"gate_permission_is_one_use_and_keeps_the_scene_protected", ^{
            PGExecutionPolicy *policy = [[PGExecutionPolicy alloc] initWithAllowsRestart:YES];
            PGOverlayGate *gate = [PGOverlayGate new];
            NSArray *nodes = @[Node(@"Button", @"subscribe", @"Subscribe $9.99", (PGElementRect){40, 650, 300, 50}), Node(@"Button", @"back", @"Back", (PGElementRect){10, 60, 40, 40})];
            PGOverlayDecision *decision = Decide(gate, nodes, 1);
            [policy observeDecision:decision scene:@"paywall"];
            Require([TraceWithPolicy(decision.operate, nodes, NO, policy)[@"result"] integerValue] == PGOperateResultSuccess && PGTestTapCount == 1, @"the real gate's coordinate close must remain usable");
            NSDictionary *replay = TraceWithPolicy(decision.operate, nodes, NO, policy);
            Require([Event(replay, @"action_blocked")[@"reason"] isEqual:@"protected_scene"] && PGTestTapCount == 1 && policy.protectedScene, @"a successful close call cannot be replayed or prove that protection ended");
        });
        scenario(@"gate_permission_rejects_mutation_and_expires_at_next_step", ^{
            for(NSString *change in @[@"rect", @"query", @"text", @"path", @"step"]) {
                PGExecutionPolicy *policy = [[PGExecutionPolicy alloc] initWithAllowsRestart:YES];
                PGOverlayDecision *decision = [PGOverlayDecision new]; decision.action = PGOverlayActionOperate;
                PGOperate *operate = [PGOperate clickOnNode:Node(@"Button", @"close", @"Close", (PGElementRect){10, 60, 40, 40})];
                NSMutableDictionary *point = [@{@"x": @10, @"y": @60} mutableCopy];
                operate.path = @[point, @{@"x": @20, @"y": @80}]; decision.operate = operate;
                [policy observeDecision:decision scene:@"image"];
                if([change isEqual:@"rect"]) operate.rect = (PGElementRect){100, 600, 200, 50};
                if([change isEqual:@"query"]) operate.queryIdentifier = @"install";
                if([change isEqual:@"text"]) operate.text = @"Install";
                if([change isEqual:@"path"]) point[@"x"] = @300;
                if([change isEqual:@"step"]) [policy beginStep];
                Require([Event(TraceWithPolicy(operate, @[], NO, policy), @"action_blocked")[@"reason"] isEqual:@"protected_scene"] && PGTestTapCount == 0, @"a changed or previous-step plan cannot use the gate's old permit");
            }
        });
        scenario(@"protected_coordinate_permission_rejects_element_resolution", ^{
            PGExecutionPolicy *policy = [[PGExecutionPolicy alloc] initWithAllowsRestart:YES];
            PGOverlayDecision *decision = [PGOverlayDecision new]; decision.action = PGOverlayActionOperate;
            decision.operate = [PGOperate clickOnNode:Node(@"Button", @"close", @"Close", (PGElementRect){10, 60, 40, 40})];
            [policy observeDecision:decision scene:@"ad"];
            Require([Event(TraceWithPolicy(decision.operate, @[], YES, policy), @"action_blocked")[@"reason"] isEqual:@"protected_element_resolution"] && PGTestTapCount == 0, @"a gate close must not resolve its backing CTA element");
        });
        scenario(@"protected_hold_releases_only_after_gate_decision_none", ^{
            PGExecutionPolicy *policy = [[PGExecutionPolicy alloc] initWithAllowsRestart:YES];
            [policy holdForScene:@"image"];
            PGOperate *business = [PGOperate clickOnNode:Node(@"Button", @"article", @"Read", (PGElementRect){40, 100, 120, 44})];
            Require([TraceWithPolicy(business, @[], NO, policy)[@"result"] integerValue] == PGOperateResultSkipped, @"exhausted protected scenes cannot fall into ordinary exploration");
            [policy beginStep];
            Require(policy.protectedScene, @"observation failure and the next step do not clear protection");
            [policy observeDecision:[PGOverlayDecision new] scene:@"image"];
            Require([TraceWithPolicy(business, @[], NO, policy)[@"result"] integerValue] == PGOperateResultSuccess && PGTestTapCount == 1, @"a gate's verified ordinary return releases the boundary");
        });
        scenario(@"click_correction_cannot_authorize_a_replacement_observation", ^{
            PGExecutionPolicy *policy = [[PGExecutionPolicy alloc] initWithAllowsRestart:YES];
            PGStepScreen *screen = [PGStepScreen new]; screen.screenSize = CGSizeMake(390, 844);
            PGElementNode *control = Node(@"Button", @"offer", @"Install", (PGElementRect){40, 600, 300, 44});
            PGHostStepSnapshotNodes = @[control]; PGTestCoveringControl = control;
            PGOperate *guess = [PGOperate new]; guess.act = @"CLICK"; guess.rect = control.rect;
            PGClickCorrection *correction = [[PGClickCorrector new] correctOperate:guess application:[XCUIApplication new] screen:screen pixelNodes:@[] pixelSize:screen.screenSize];
            Require(correction.corrected, @"the production corrector supplied a replacement hierarchy");
            [policy holdForScene:@"corrected_observation"];
            Require([TraceWithPolicy(correction.operate, correction.nodes, NO, policy)[@"result"] integerValue] == PGOperateResultSkipped && PGTestTapCount == 0, @"a corrected target must return to classification before receiving an execution permit");
            PGHostStepSnapshotNodes = nil;
        });
        scenario(@"injection_rechecks_foreground_after_query_and_gesture_preparation", ^{
            PGTestBackgroundOnStateRead = 2;
            PGOperate *operate = [PGOperate clickOnNode:Node(@"Button", @"read", @"Read", (PGElementRect){40, 100, 120, 44})];
            NSDictionary *trace = Trace(operate, @[], NO);
            Require([trace[@"result"] integerValue] == PGOperateResultSkipped && [Event(trace, @"action_blocked")[@"reason"] isEqual:@"target_not_foreground"] && PGTestTapCount == 0, @"losing foreground after the initial check must prevent injection");
        });
        scenario(@"fresh_query_target_rechecks_destructive_semantics", ^{
            PGElementNode *old = Node(@"Button", @"action", @"Read", (PGElementRect){40, 100, 120, 44});
            PGTestSnapshotNodes = @[Node(@"Button", @"action", @"Delete account", old.rect)];
            PGOperate *operate = [PGOperate operateFromDictionary:@{@"act": @"CLICK_ID", @"id": @"action"}];
            NSDictionary *trace = Trace(operate, @[old], NO);
            Require([trace[@"result"] integerValue] == PGOperateResultSkipped && [Event(trace, @"action_blocked")[@"reason"] isEqual:@"destructive_target"] && PGTestTapCount == 0, @"query results can change the target's semantics even when its identifier stayed the same");
        });
        scenario(@"disabled_restart_is_enforced_at_actual_lifecycle_boundary", ^{
            PGExecutionPolicy *policy = [[PGExecutionPolicy alloc] initWithAllowsRestart:NO];
            for(NSString *source in @[@"ad_exit", @"ad_confirmation_exit", @"paywall_exit", @"form_exit", @"remote_command", @"scheduled_case", @"slow_step", @"explore_idle"]) {
                PGOperate *operate = [PGOperate restartWithSource:source]; operate.act = @"restart";
                NSDictionary *trace = TraceWithPolicy(operate, @[], NO, policy);
                Require([trace[@"anomalies"][@"anomalies"][@"restart_attempts"] integerValue] == 0 && [trace[@"anomalies"][@"anomalies"][@"blocked_restart"] integerValue] == 1 && operate.restartID == nil, @"every command origin shares the same case-insensitive restart denial");
                if([source isEqual:@"ad_exit"]) NSLog(@"whitebox_permission_restart %@", trace[@"summary"]);
                Require([PGAppRestart restartApplication:[XCUIApplication new] source:source policy:policy log:nil] == nil, @"direct callers cannot bypass the last terminate boundary");
            }
            Require(PGTestTerminateCount == 0 && PGTestLaunchCount == 0, @"a denied restart issues neither lifecycle call");
        });
        scenario(@"appwatch_cannot_override_shared_restart_denial_and_can_still_activate", ^{
            for(NSString *source in @[@"foreground_process", @"covering_screen", @"foreign_screen"]) {
                PGResetTestTransport();
                PGAppWatch *watch = [[PGAppWatch alloc] initWithPolicy:[[PGExecutionPolicy alloc] initWithAllowsRestart:NO]];
                XCUIApplication *app = [XCUIApplication new];
                for(NSInteger i = 0; i < 4; i++) {
                    if([source isEqual:@"foreign_screen"]) [watch returnFromForeignScreen:app allowsRestart:YES];
                    else if([source isEqual:@"covering_screen"]) {
                        [watch setValue:[NSDate dateWithTimeIntervalSinceNow:-5] forKey:@"coveredSince"];
                        [watch considerCovered:YES application:app allowsRestart:YES];
                    } else {
                        app.state = XCUIApplicationStateNotRunning;
                        [watch setValue:[NSDate dateWithTimeIntervalSinceNow:-5] forKey:@"leftSince"];
                        [watch considerProcess:app allowsRestart:YES];
                    }
                }
                Require(PGTestTerminateCount == 0 && PGTestLaunchCount == 0 && watch.lastRecovery != PGAppWatchRecoveryRestart, @"caller-level allowsRestart cannot override the run's policy or falsely confirm a restart");
                if(![source isEqual:@"covering_screen"]) Require(app.state == XCUIApplicationStateRunningForeground, @"background recovery must retain activation when restart is disabled");
            }
        });
        scenario(@"resolved_partial_text_and_small_rectangles_cannot_inject_into_destructive_nodes", ^{
            PGElementNode *danger = Node(@"Button", @"account.delete", @"Delete account", (PGElementRect){40, 600, 300, 44});
            for(NSDictionary *command in @[@{@"act": @"CLICK_TEXT", @"text": @"account"},
                                           @{@"act": @"CLICK", @"pos": @[@150, @620, @2, @2]},
                                           @{@"act": @"TYPE", @"pos": @[@150, @620, @2, @2], @"text": @"test"}]) {
                PGTestSnapshotNodes = @[danger];
                NSDictionary *trace = Trace([PGOperate operateFromDictionary:command], @[danger], NO);
                Require([Event(trace, @"action_blocked")[@"reason"] isEqual:@"destructive_target"] && PGTestTapCount == 0, @"check the resolved injection point, not just the original query or rectangle shape");
            }
        });
        scenario(@"point_commands_and_type_focus_cannot_bypass_destructive_target_checks", ^{
            PGElementNode *danger = Node(@"Button", @"account.delete", @"Delete account", (PGElementRect){40, 600, 300, 44});
            for(NSString *act in @[@"CLICK", @"TYPE"]) {
                PGOperate *operate = [PGOperate new]; operate.act = act;
                operate.rect = (PGElementRect){150, 620, 1, 1}; operate.text = [act isEqual:@"TYPE"] ? @"ordinary input" : @"";
                NSDictionary *trace = Trace(operate, @[danger], NO);
                Require([Event(trace, @"action_blocked")[@"reason"] isEqual:@"destructive_target"] && PGTestTapCount == 0, @"point commands and TYPE's preliminary focus tap must not enter a known destructive control");
            }
        });
        scenario(@"missing_permission_fails_closed_without_lifecycle_or_gesture", ^{
            NSDictionary *trace = TraceWithPolicy([PGOperate restart], @[], NO, nil);
            Require([Event(trace, @"action_blocked")[@"reason"] isEqual:@"missing_execution_policy"] && PGTestTerminateCount == 0 && PGTestLaunchCount == 0, @"missing wiring must be visible and fail closed");
        });
        scenario(@"disabled_restart_cannot_escape_from_paywall_gate", ^{
            PGOverlayGate *gate = [PGOverlayGate new]; gate.allowsRestart = NO;
            NSArray *nodes = @[Node(@"Button", @"subscribe", @"Subscribe $9.99", (PGElementRect){40, 650, 300, 50}), Node(@"Button", @"back", @"Back", (PGElementRect){10, 60, 40, 40})];
            for(NSInteger step = 0; step < 7; step++) {
                PGOverlayDecision *decision = Decide(gate, nodes, 1);
                Require(decision.action == PGOverlayActionOperate, @"disabled recovery must not release the protected paywall to the model");
                PGExecutionPolicy *policy = [[PGExecutionPolicy alloc] initWithAllowsRestart:NO];
                [policy observeDecision:decision scene:@"overlay"];
                if([decision.operate.act isEqual:@"RESTART"]) {
                    NSDictionary *trace = TraceWithPolicy(decision.operate, nodes, NO, policy);
                    Require([Event(trace, @"action_blocked")[@"reason"] isEqual:@"restart_disabled"] && decision.operate.restartID == nil, @"denial keeps an explicit reason and no issued restart identity");
                }
            }
            Require(PGTestTerminateCount == 0 && PGTestLaunchCount == 0, @"skipRestart must prohibit actual lifecycle calls even in the early overlay branch");
        });
        scenario(@"restart_lifecycle_is_counted_once_and_keeps_its_source", ^{
            PGOperate *operate = [PGOperate restartWithSource:@"whitebox"];
            NSDictionary *trace = Trace(operate, @[], NO);
            NSDictionary *counts = trace[@"anomalies"][@"anomalies"];
            Require(PGTestTerminateCount == 1 && PGTestLaunchCount == 1 && operate.restartID.length > 0, @"actual terminate/launch pair returns a restart identity");
            Require([counts[@"restart_attempts"] integerValue] == 1 && [counts[@"restart_commands_returned"] integerValue] == 1 && [counts[@"restart_execution_failures"] integerValue] == 0 && [counts[@"restart_source_whitebox"] integerValue] == 1, @"action plus lifecycle events must not double count");
            Require([counts[@"hang_detected"] integerValue] == 0, @"command return does not prove a hang or successful recovery");
        });
        scenario(@"restart_transport_failures_keep_the_actual_phase", ^{
            for(NSString *failure in @[@"terminate", @"launch"]) {
                PGResetTestTransport(); PGTestLifecycleFailure = failure;
                NSDictionary *trace = Trace([PGOperate restartWithSource:@"whitebox_failure"], @[], NO);
                NSDictionary *counts = trace[@"anomalies"][@"anomalies"];
                Require([trace[@"result"] integerValue] == PGOperateResultExecutionFailed && [counts[@"restart_attempts"] integerValue] == 1 && [counts[@"restart_commands_returned"] integerValue] == 0 && [counts[@"restart_execution_failures"] integerValue] == 1, @"failed lifecycle commands must remain failed, not recovered");
                NSDictionary *failed = nil;
                for(NSDictionary *event in trace[@"events"]) if([event[@"event_type"] isEqual:@"app_restart"] && [event[@"phase"] isEqual:@"execution_failed"]) failed = event;
                Require([failed[@"lifecycle_stage"] isEqual:failure], @"failure records exact terminate/launch stage");
            }
        });
        scenario(@"restart_unexecuted_and_initial_state_failure_do_not_count", ^{
            [PGOperate restartWithSource:@"overridden_plan"];
            PGTestFailStateRead = 1;
            NSDictionary *trace = Trace([PGOperate restartWithSource:@"not_reached"], @[], NO);
            Require(PGTestTerminateCount == 0 && PGTestLaunchCount == 0 && [trace[@"anomalies"][@"anomalies"][@"restart_attempts"] integerValue] == 0, @"planned restart and initial state failure never reach the execution boundary");
        });
        scenario(@"restart_final_state_failure_does_not_erase_returned_lifecycle_evidence", ^{
            PGTestFailStateRead = 3;
            PGOperate *operate = [PGOperate restartWithSource:@"whitebox"];
            NSDictionary *trace = Trace(operate, @[], NO);
            Require([trace[@"result"] integerValue] == PGOperateResultExecutionFailed && operate.restartID.length > 0 && [trace[@"anomalies"][@"anomalies"][@"restart_commands_returned"] integerValue] == 1, @"lifecycle return and later status-query failure are separate facts");
        });
        scenario(@"all_appwatch_restart_paths_share_lifecycle_accounting", ^{
            for(NSString *source in @[@"foreground_process", @"covering_screen", @"foreign_screen"]) {
                PGResetTestTransport();
                NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
                PGEventLog *log = [[PGEventLog alloc] initWithDirectory:directory];
                PGAppWatch *watch = [[PGAppWatch alloc] initWithPolicy:[[PGExecutionPolicy alloc] initWithAllowsRestart:YES]]; watch.eventLog = log;
                XCUIApplication *application = [XCUIApplication new];
                for(NSInteger i = 0; i < 3; i++) {
                    if([source isEqual:@"foreign_screen"]) [watch returnFromForeignScreen:application allowsRestart:YES];
                    else if([source isEqual:@"covering_screen"]) {
                        [watch setValue:[NSDate dateWithTimeIntervalSinceNow:-5] forKey:@"coveredSince"];
                        [watch considerCovered:YES application:application allowsRestart:YES];
                    } else {
                        application.state = XCUIApplicationStateNotRunning;
                        [watch setValue:[NSDate dateWithTimeIntervalSinceNow:-5] forKey:@"leftSince"];
                        [watch considerProcess:application allowsRestart:YES];
                    }
                }
                NSDictionary *counts = [log.anomalies fields][@"anomalies"];
                Require(PGTestTerminateCount == 1 && PGTestLaunchCount == 1 && [counts[@"restart_attempts"] integerValue] == 1 && [counts[[@"restart_source_" stringByAppendingString:source]] integerValue] == 1, @"AppWatch internal restarts must not disappear from the report");
                [log finish]; [[NSFileManager defaultManager] removeItemAtPath:directory error:NULL];
            }
        });
        scenario(@"restart_events_are_deduplicated_and_do_not_accept_spoofed_command_provenance", ^{
            PGAnomalyTrail *trail = [PGAnomalyTrail new];
            NSDictionary *attempt = @{@"event_type": @"app_restart", @"restart_id": @"one", @"phase": @"attempt", @"source": @"test"};
            NSDictionary *returned = @{@"event_type": @"app_restart", @"restart_id": @"one", @"phase": @"commands_returned"};
            for(NSInteger i = 0; i < 3; i++) { [trail noteEvent:attempt]; [trail noteEvent:returned]; }
            [trail noteEvent:@{@"event_type": @"app_restart", @"restart_id": @"truncated", @"phase": @"commands_returned"}];
            Require([[trail fields][@"anomalies"][@"restart_attempts"] integerValue] == 1 && [[trail fields][@"anomalies"][@"restart_commands_returned"] integerValue] == 1, @"replayed and orphaned lifecycle events cannot inflate counts");
            PGOperate *remote = [PGOperate operateFromDictionary:@{@"act": @"restart", @"restartSource": @"forged", @"restartID": @"forged"}];
            Require(remote.restartSource == nil && remote.restartID == nil, @"untrusted command JSON cannot spoof execution metadata");
        });
        scenario(@"feedback_waits_and_protected_interruptions_do_not_spend_recovery_budget", ^{
            PGExplorationFeedback *feedback = [[PGExplorationFeedback alloc] initWithModel:[PGModel new] log:nil];
            PGBlockRecovery *block = [PGBlockRecovery new];
            PGStepScreen *screen = [PGStepScreen new]; screen.usePoints = YES; screen.activity = @"Example.Page";
            screen.nodes = @[Node(@"Button", @"first", @"First", (PGElementRect){40, 100, 120, 44})];
            [feedback beginStep]; [feedback observeScreen:screen];
            [feedback prepareOperate:[PGOperate clickOnNode:screen.nodes.firstObject] screen:screen]; [feedback finishStep];
            for(NSInteger i = 0; i < 30; i++) {
                [feedback beginStep]; [feedback observeScreen:screen];
                Require([feedback recoveryForSignature:@"page" guard:block allowsRestart:YES] == nil, @"an unexecuted pending plan cannot spend recovery budget");
                [feedback finishStep];
            }
            [feedback interrupt];
            for(NSInteger i = 0; i < 10; i++) {
                [feedback beginStep]; [feedback observeScreen:screen];
                [feedback noteExecution:[PGOperate clickOnNode:screen.nodes.firstObject] result:PGOperateResultSuccess screen:screen];
                [feedback interrupt]; [feedback finishStep];
                [feedback beginStep]; [feedback observeScreen:screen];
                Require([feedback recoveryForSignature:@"page" guard:block allowsRestart:YES] == nil, @"protected/explicit interruption must not leave an ordinary opportunity behind");
                [feedback finishStep];
            }
        });
        scenario(@"feedback_semantic_value_progress_resets_the_actual_recovery_pipeline", ^{
            PGExplorationFeedback *feedback = [[PGExplorationFeedback alloc] initWithModel:[PGModel new] log:nil];
            PGBlockRecovery *block = [PGBlockRecovery new];
            PGElementNode *toggle = Node(@"Switch", @"setting", @"Setting", (PGElementRect){40, 100, 120, 44}); toggle.value = @"0";
            PGStepScreen *screen = [PGStepScreen new]; screen.usePoints = YES; screen.activity = @"Example.Settings"; screen.nodes = @[toggle];
            for(NSInteger i = 0; i < 30; i++) {
                [feedback beginStep]; [feedback observeScreen:screen];
                Require([feedback recoveryForSignature:@"same-controls" guard:block allowsRestart:YES] == nil, @"confirmed value changes are progress under a stable control signature");
                [feedback noteExecution:[PGOperate clickOnNode:toggle] result:PGOperateResultSuccess screen:screen];
                [feedback finishStep]; toggle.value = i % 2 == 0 ? @"1" : @"0";
            }
            [feedback beginStep]; [feedback observeScreen:screen]; [feedback recoveryForSignature:@"same-controls" guard:block allowsRestart:YES]; [feedback finishStep];
            for(NSInteger i = 0; i < 3; i++) {
                [feedback beginStep]; [feedback observeScreen:screen];
                [feedback noteExecution:[PGOperate clickOnNode:toggle] result:PGOperateResultSuccess screen:screen]; [feedback finishStep];
                [feedback beginStep]; [feedback observeScreen:screen];
                PGOperate *recovery = [feedback recoveryForSignature:@"same-controls" guard:block allowsRestart:YES];
                Require(i < 2 ? recovery == nil : [recovery.act isEqual:@"SWIPE_UP"], @"real stalled attempts must still escalate after progress stops");
                [feedback finishStep];
            }
        });
        scenario(@"feedback_no_candidate_still_has_finite_recovery", ^{
            PGExplorationFeedback *feedback = [[PGExplorationFeedback alloc] initWithModel:[PGModel new] log:nil];
            PGBlockRecovery *block = [PGBlockRecovery new]; PGStepScreen *screen = [PGStepScreen new]; screen.nodes = @[];
            for(NSInteger i = 0; i < 5; i++) {
                [feedback beginStep]; [feedback observeScreen:screen];
                PGOperate *recovery = [feedback recoveryForSignature:@"empty" guard:block allowsRestart:YES];
                Require(i < 4 ? recovery == nil : [recovery.act isEqual:@"SWIPE_UP"], @"no-candidate ordinary decisions must not wait forever");
                [feedback prepareOperate:[PGOperate new] screen:screen]; [feedback finishStep];
            }
        });
        scenario(@"recovery_wait_observations_do_not_advance_or_consume_escalation", ^{
            PGBlockRecovery *block = [PGBlockRecovery new];
            for(NSInteger i = 0; i < 30; i++)
                Require([block noteSignature:@"page" allowsRestart:YES advance:NO] == nil, @"passive observations cannot consume recovery stages");
            for(NSInteger i = 0; i < 3; i++)
                Require([block noteSignature:@"page" allowsRestart:YES advance:YES] == nil, @"only actual ordinary opportunities count toward stuck threshold");
            Require([[block noteSignature:@"page" allowsRestart:YES advance:YES].act isEqual:@"SWIPE_UP"], @"four actual stuck opportunities still recover");
            for(NSInteger i = 0; i < 30; i++)
                Require([block noteSignature:@"page" allowsRestart:YES advance:NO] == nil, @"a wait between recovery stages cannot issue a forced back/restart");
            Require([[block noteSignature:@"page" allowsRestart:YES advance:YES].act isEqual:@"FORCE_BACK"], @"real no progress must retain the next recovery stage");
        });
        scenario(@"semantic_progress_resets_recovery_with_unchanged_control_signature", ^{
            PGBlockRecovery *block = [PGBlockRecovery new];
            for(NSInteger i = 0; i < 30; i++) {
                [block noteProgress];
                Require([block noteSignature:@"same-controls" allowsRestart:YES advance:YES] == nil, @"changing semantic values must not be called stuck just because controls are stable");
            }
        });
        scenario(@"cold_launch_decorative_frames_do_not_trigger_recovery_before_controls_arrive", ^{
            __block NSTimeInterval now = 0;
            PGStartupGate *gate = [[PGStartupGate alloc] initWithClock:^NSTimeInterval { return now; }];
            PGBlockRecovery *block = [PGBlockRecovery new];
            PGStepScreen *screen = [PGStepScreen new]; screen.usePoints = YES; screen.fingerprint = 1;
            screen.nodes = @[Node(@"Image", @"launch.logo", @"Logo", (PGElementRect){0, 0, 390, 844})];
            for(NSInteger step = 0; step < 10; step++)
            {
                now = step;
                if([gate shouldWaitForScreen:screen application:(id)[NSObject new]]) continue;
                PGOperate *recovery = [block noteSignature:@"startup" allowsRestart:YES];
                Require(recovery == nil, @"a cold launch must not be swiped/backed/restarted before its first controls arrive");
            }
            now = 10;
            screen.nodes = @[Node(@"Button", @"continue", @"Continue", (PGElementRect){30, 740, 330, 44})];
            Require(![gate shouldWaitForScreen:screen application:(id)[NSObject new]], @"business controls end the wait immediately");
            screen.nodes = @[Node(@"Image", @"photo", @"", (PGElementRect){0, 0, 390, 844})];
            Require(![gate shouldWaitForScreen:screen application:(id)[NSObject new]], @"later image-only pages must not rearm startup grace");
        });
        scenario(@"startup_deadline_is_wall_clock_bounded_despite_animation_and_relaunch_is_explicit", ^{
            __block NSTimeInterval now = 40;
            PGStartupGate *gate = [[PGStartupGate alloc] initWithClock:^NSTimeInterval { return now; }];
            PGStepScreen *screen = [PGStepScreen new]; screen.usePoints = YES;
            screen.nodes = @[Node(@"Image", @"logo", @"", (PGElementRect){0, 0, 390, 844})];
            for(NSInteger step = 0; step < 15; step++)
            {
                now = 40 + step; screen.fingerprint = step + 1; screen.activity = [NSString stringWithFormat:@"Frame.%ld", (long)step];
                Require([gate shouldWaitForScreen:screen application:(id)[NSObject new]], @"animation must not cancel or extend the launch deadline");
            }
            now = 55;
            Require(![gate shouldWaitForScreen:screen application:(id)[NSObject new]], @"image-only apps receive ordinary exploration after the finite grace");
            now = 80;
            Require(![gate shouldWaitForScreen:screen application:(id)[NSObject new]], @"a new fingerprint is not another launch");
            [gate noteLaunch];
            Require([gate shouldWaitForScreen:screen application:(id)[NSObject new]], @"only a real launch explicitly rearms grace");
        });
        scenario(@"startup_pixel_regions_use_shared_semantics_and_unknown_is_not_ready", ^{
            PGResetTestTransport();
            __block NSTimeInterval now = 0;
            PGStartupGate *gate = [[PGStartupGate alloc] initWithClock:^NSTimeInterval { return now; }];
            PGStepScreen *screen = [PGStepScreen new]; screen.fingerprint = 1; screen.usePoints = NO;
            screen.nodes = @[Node(@"Image", @"pixel", @"", (PGElementRect){0, 0, 1170, 2532})];
            @try
            {
                PGTestSnapshotFailure = @"unreadable";
                Require(![gate shouldWaitForScreen:screen application:(id)[NSObject new]], @"unknown hierarchy stays on the existing ownership path");
                PGTestSnapshotFailure = nil;
                PGHostStepSnapshotNodes = @[Node(@"Image", @"logo", @"", (PGElementRect){0, 0, 390, 844})];
                Require([gate shouldWaitForScreen:screen application:(id)[NSObject new]], @"pixel frames borrow current point semantics");
                PGHostStepSnapshotNodes = @[Node(@"Button", @"action", @"Start", (PGElementRect){30, 740, 330, 44})];
                Require(![gate shouldWaitForScreen:screen application:(id)[NSObject new]], @"an actual control releases the gate");
            }
            @finally { PGHostStepSnapshotNodes = nil; PGResetTestTransport(); }
        });
        scenario(@"startup_gate_recognizes_cross_platform_controls", ^{
            for(NSString *controlType in @[@"WebView", @"Tab", @"DatePicker", @"CheckBox", @"RadioButton", @"PopUpButton"])
            {
                __block NSTimeInterval now = 1;
                PGStartupGate *gate = [[PGStartupGate alloc] initWithClock:^NSTimeInterval { return now; }];
                PGStepScreen *screen = [PGStepScreen new]; screen.usePoints = YES; screen.fingerprint = 10;
                PGElementNode *passive = Node(controlType, @"passive", @"", (PGElementRect){0, 0, 390, 600});
                passive.clickable = NO; passive.interactive = NO; passive.scrollable = NO;
                screen.nodes = @[passive];
                Require([gate shouldWaitForScreen:screen application:(id)[NSObject new]],
                    @"non-interactive cross-platform placeholder still waits");
                PGElementNode *active = Node(controlType, @"active", controlType, (PGElementRect){0, 100, 390, 44});
                active.clickable = YES; active.interactive = YES;
                screen.nodes = @[active];
                Require(![gate shouldWaitForScreen:screen application:(id)[NSObject new]],
                    @"interactive cross-platform controls release startup gate immediately");
            }
        });
        scenario(@"letterboxed_gallery_with_counter_is_protected_on_its_first_frame", ^{
            NSArray *nodes = @[
                Node(@"Image", @"", @"", (PGElementRect){0, 286, 390, 300}),
                Node(@"Button", @"", @"btn common close wh", (PGElementRect){5, 40, 44, 44}),
                Node(@"StaticText", @"", @"3 / 20", (PGElementRect){170, 780, 70, 30}),
                Node(@"Button", @"", @"共享", (PGElementRect){330, 780, 44, 44})];
            PGStepScreen *screen = [PGStepScreen new]; screen.nodes = nodes; screen.usePoints = YES; screen.screenSize = CGSizeMake(390, 844); screen.fingerprint = 1;
            PGOverlayDecision *d = [[PGImageGate new] decisionForScreen:screen application:(id)[NSObject new]];
            Require(d.action == PGOverlayActionOperate && [d.operate.act isEqual:@"CLICK"] && d.operate.rect.top == 40, @"black bars must not release a gallery or turn Share into its close");
        });
        scenario(@"image_gate_never_uses_a_share_corner_as_close", ^{
            for(NSString *share in @[@"共享", @"分享", @"Share", @"مشاركة"])
            {
                PGElementNode *image = Node(@"Image", @"", @"gallery", (PGElementRect){0, 0, 390, 750});
                PGStepScreen *screen = [PGStepScreen new]; screen.nodes = @[image, Node(@"Button", @"", share, (PGElementRect){330, 780, 44, 44})];
                screen.usePoints = YES; screen.screenSize = CGSizeMake(390, 844); screen.fingerprint = 1;
                PGOverlayDecision *d = [[PGImageGate new] decisionForScreen:screen application:(id)[NSObject new]];
                Require(d.action == PGOverlayActionOperate && [d.operate.act isEqual:@"BACK"], @"sharing is never a valid image close");
            }
        });
        scenario(@"recognized_preview_cannot_fall_back_to_model_after_recovery_or_pixel_changes", ^{
            PGImageGate *gate = [PGImageGate new];
            PGStepScreen *screen = [PGStepScreen new]; screen.usePoints = YES; screen.screenSize = CGSizeMake(390, 844);
            screen.nodes = @[Node(@"Image", @"", @"gallery", (PGElementRect){0, 0, 390, 750})];
            NSInteger foregrounds = 0;
            for(NSInteger i = 0; i < 10; i++)
            {
                screen.fingerprint = i + 1;
                PGOverlayDecision *d = [gate decisionForScreen:screen application:(id)[NSObject new]];
                Require(d.action != PGOverlayActionNone, @"an unresolved preview must stay protected, including after the recovery budget");
                if(d.action == PGOverlayActionForeground) foregrounds++;
                if(i >= 3) Require(d.action == PGOverlayActionOperate && d.operate.act.length == 0, @"exhausted preview recovery must hold rather than repeatedly inject");
            }
            Require(foregrounds == 1, @"pixel changes must not renew the foreground-return budget");
            screen.nodes = @[Node(@"Button", @"home", @"Home", (PGElementRect){20, 100, 100, 44})];
            Require([gate decisionForScreen:screen application:(id)[NSObject new]].action != PGOverlayActionNone, @"one absent preview observation cannot prove exit");
            Require([gate decisionForScreen:screen application:(id)[NSObject new]].action == PGOverlayActionNone, @"two fresh business observations release the preview");
        });
        scenario(@"gallery_counter_alone_and_content_images_do_not_trigger_image_gate", ^{
            for(NSArray *nodes in @[
                @[Node(@"StaticText", @"", @"3 / 20", (PGElementRect){170, 780, 70, 30})],
                @[Node(@"Image", @"", @"Article", (PGElementRect){0, 100, 390, 300}), Node(@"Button", @"", @"Back", (PGElementRect){5, 40, 44, 44})]])
            {
                PGStepScreen *screen = [PGStepScreen new]; screen.usePoints = YES; screen.screenSize = CGSizeMake(390, 844); screen.nodes = nodes; screen.fingerprint = 1;
                Require([[PGImageGate new] decisionForScreen:screen application:(id)[NSObject new]].action == PGOverlayActionNone, @"ordinary progress and article images are not sufficient preview evidence");
            }
        });
        scenario(@"gallery_page_counter_disappearing_does_not_restore_generic_exploration", ^{
            for(NSString *counter in @[@"3 / 20", @"٣ / ٢٠", @"３／２０"])
            {
                PGImageGate *gate = [PGImageGate new];
                PGStepScreen *screen = [PGStepScreen new]; screen.usePoints = YES; screen.screenSize = CGSizeMake(390, 844); screen.fingerprint = 1;
                NSArray *chrome = @[Node(@"Image", @"", @"", (PGElementRect){0, 286, 390, 300}), Node(@"Button", @"", @"Close", (PGElementRect){5, 40, 44, 44})];
                screen.nodes = [chrome arrayByAddingObject:Node(@"StaticText", @"", counter, (PGElementRect){170, 780, 70, 30})];
                Require([gate decisionForScreen:screen application:(id)[NSObject new]].action != PGOverlayActionNone, @"localized page counters must anchor a letterboxed viewer");
                screen.nodes = chrome;
                for(NSInteger i = 0; i < 5; i++)
                {
                    screen.fingerprint++;
                    Require([gate decisionForScreen:screen application:(id)[NSObject new]].action != PGOverlayActionNone, @"a hidden page counter cannot release retained preview chrome");
                }
            }
        });
        scenario(@"unreadable_preview_frames_break_exit_confirmation", ^{
            PGImageGate *gate = [PGImageGate new];
            PGStepScreen *screen = [PGStepScreen new]; screen.usePoints = YES; screen.screenSize = CGSizeMake(390, 844); screen.fingerprint = 1;
            screen.nodes = @[Node(@"Image", @"", @"gallery", (PGElementRect){0, 0, 390, 750})];
            [gate decisionForScreen:screen application:(id)[NSObject new]];
            screen.nodes = @[Node(@"Button", @"home", @"Home", (PGElementRect){20, 100, 100, 44})];
            [gate decisionForScreen:screen application:(id)[NSObject new]];
            screen.hierarchyUnread = YES;
            Require([gate decisionForScreen:screen application:(id)[NSObject new]].action != PGOverlayActionNone, @"a failed hierarchy read cannot release protection");
            screen.hierarchyUnread = NO;
            Require([gate decisionForScreen:screen application:(id)[NSObject new]].action != PGOverlayActionNone, @"exit observations must start again after a failed read");
            Require([gate decisionForScreen:screen application:(id)[NSObject new]].action == PGOverlayActionNone, @"two new readable observations confirm exit");
        });
        scenario(@"image_only_business_icons_can_confirm_preview_exit_but_splash_cannot", ^{
            PGImageGate *gate = [PGImageGate new];
            PGStepScreen *screen = [PGStepScreen new]; screen.usePoints = YES; screen.screenSize = CGSizeMake(390, 844); screen.fingerprint = 1;
            screen.nodes = @[Node(@"Image", @"", @"gallery", (PGElementRect){0, 0, 390, 750})];
            [gate decisionForScreen:screen application:(id)[NSObject new]];
            screen.nodes = @[Node(@"Image", @"", @"Logo", (PGElementRect){150, 300, 77, 77})];
            for(NSInteger i = 0; i < 3; i++) Require([gate decisionForScreen:screen application:(id)[NSObject new]].action != PGOverlayActionNone, @"a launch image is not a confirmed business return");
            screen.nodes = @[Node(@"Image", @"settings", @"", (PGElementRect){340, 60, 30, 30}), Node(@"Image", @"home", @"", (PGElementRect){40, 780, 30, 30})];
            Require([gate decisionForScreen:screen application:(id)[NSObject new]].action != PGOverlayActionNone, @"first business observation remains protected");
            Require([gate decisionForScreen:screen application:(id)[NSObject new]].action == PGOverlayActionNone, @"image-backed business controls can confirm the return without requiring typed Buttons");
        });
        scenario(@"gallery_previous_photo_button_is_not_selected_as_exit", ^{
            PGStepScreen *screen = [PGStepScreen new]; screen.usePoints = YES; screen.screenSize = CGSizeMake(390, 844); screen.fingerprint = 1;
            screen.nodes = @[Node(@"Image", @"", @"gallery", (PGElementRect){0, 0, 390, 750}),
                Node(@"Button", @"", @"Back", (PGElementRect){80, 780, 44, 44}),
                Node(@"Button", @"", @"Close", (PGElementRect){5, 40, 44, 44})];
            PGOverlayDecision *d = [[PGImageGate new] decisionForScreen:screen application:(id)[NSObject new]];
            Require(d.action == PGOverlayActionOperate && d.operate.rect.top == 40, @"a gallery's footer Back is pagination, not its close");
        });
        scenario(@"pixel_gallery_checks_current_shared_semantics_on_first_frame_and_same_fingerprint", ^{
            PGImageGate *gate = [PGImageGate new];
            PGStepScreen *screen = [PGStepScreen new]; screen.usePoints = NO; screen.screenSize = CGSizeMake(390, 844); screen.pixelSize = CGSizeMake(1170, 2532); screen.fingerprint = 1;
            NSMutableArray *pixels = [NSMutableArray array];
            for(NSInteger i = 0; i < 6; i++) [pixels addObject:Node(@"Image", @"", @"", (PGElementRect){i * 100, 600, 80, 120})];
            screen.nodes = pixels;
            PGHostStepSnapshotNodes = @[Node(@"Image", @"", @"", (PGElementRect){0, 286, 390, 300}),
                Node(@"Button", @"", @"Close", (PGElementRect){5, 40, 44, 44}), Node(@"StaticText", @"", @"1 / 20", (PGElementRect){170, 780, 70, 30})];
            PGOverlayDecision *d = [gate decisionForScreen:screen application:(id)[NSObject new]];
            Require(d.action == PGOverlayActionOperate && [d.operate.act isEqual:@"CLICK"] && d.operate.rect.top == 40, @"first pixel frame must inspect current semantic preview evidence before model selection");
            PGHostStepSnapshotNodes = @[Node(@"Button", @"home", @"Home", (PGElementRect){20, 100, 100, 44})];
            Require([gate decisionForScreen:screen application:(id)[NSObject new]].action != PGOverlayActionNone, @"the first new business read stays protected");
            Require([gate decisionForScreen:screen application:(id)[NSObject new]].action == PGOverlayActionNone, @"a matching sampled fingerprint cannot retain an old preview tree");
        });
        scenario(@"recovery_commands_are_not_observed_success", ^{
            NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
            PGEventLog *log = [[PGEventLog alloc] initWithDirectory:directory];
            [log recordEventType:@"hang_detected" fields:@{@"reason": @"cycle_recovery", @"recovery": @"RESTART", @"recovered": @YES}];
            XCUIApplication *app = [XCUIApplication new]; app.state = XCUIApplicationStateRunningForeground;
            NSString *restart = [PGAppRestart restartApplication:app source:@"same_signature" policy:[[PGExecutionPolicy alloc] initWithAllowsRestart:YES] log:log];
            [log finish];
            NSString *lines = [NSString stringWithContentsOfFile:log.filePath encoding:NSUTF8StringEncoding error:NULL];
            BOOL started = NO;
            for(NSString *line in [lines componentsSeparatedByString:@"\n"])
            {
                if(line.length == 0) continue;
                NSDictionary *event = [NSJSONSerialization JSONObjectWithData:[line dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL];
                Require(![event[@"event_type"] isEqual:@"hang_detected"] || event[@"recovered"] == nil,
                    @"request logs must not assert recovery before any post-command observation");
                if([event[@"event_type"] isEqual:@"recovery_episode"])
                {
                    if([event[@"stage"] isEqual:@"started"]) started = YES;
                    Require(![event[@"result"] isEqual:@"recovered"], @"lifecycle command return cannot confirm recovery");
                }
            }
            Require(started && restart.length > 0, @"actual lifecycle work must have an observable recovery episode");
            [[NSFileManager defaultManager] removeItemAtPath:directory error:NULL];
        });
        [results addObjectsFromArray:PGLiveTargetBindingScenarios()];
        [results addObjectsFromArray:PGIdentityBindingScenarios()];
        [results addObjectsFromArray:PGBindingQueryScenarios()];
        [results addObjectsFromArray:PGBindingBudgetScenarios()];
        [results addObjectsFromArray:PGPaywallExitRoleScenarios()];
        [results addObjectsFromArray:PGPaywallFreshExitScenarios()];
        [results addObjectsFromArray:PGPaywallNavigationScenarios()];
        [results addObjectsFromArray:PGTargetReadinessScenarios()];
        [results addObjectsFromArray:PGInteriorPointScenarios()];
        [results addObjectsFromArray:PGActionOutcomeScenarios()];
        [results addObjectsFromArray:PGVisualControlScenarios()];
        [results addObjectsFromArray:PGAlertChoiceScenarios()];
        [results addObjectsFromArray:PGRecoveryProbeScenarios()];
        [results addObjectsFromArray:PGAnonymousRecoveryScenarios()];
        [results addObjectsFromArray:PGVerificationFeedbackScenarios()];
        [results addObjectsFromArray:PGInputReadinessScenarios()];
        [results addObjectsFromArray:PGClippedGeometryScenarios()];
        [results addObjectsFromArray:PGHitTestEvidenceScenarios()];
        [results addObjectsFromArray:PGVisibilityEvidenceScenarios()];
        [results addObjectsFromArray:PGSourceIntegrityScenarios()];
        [results addObjectsFromArray:PGSourceDiagnosticsScenarios()];
#if __has_include("external_outcome_scenarios.h")
        [results addObjectsFromArray:PGExternalOutcomeScenarios()];
#endif
#if __has_include("execution_receipt_scenarios.h")
        [results addObjectsFromArray:PGExecutionReceiptScenarios()];
#endif
#if __has_include("injection_boundary_scenarios.h")
        [results addObjectsFromArray:PGInjectionBoundaryScenarios()];
#endif
#if __has_include("external_feedback_scenarios.h")
        [results addObjectsFromArray:PGExternalFeedbackScenarios()];
#endif
        NSData *json = [NSJSONSerialization dataWithJSONObject:results options:0 error:NULL];
        puts([[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding].UTF8String);
        for(NSDictionary *result in results) if(![result[@"passed"] boolValue]) return 1;
    }
    return 0;
}
