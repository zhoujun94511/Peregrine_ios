// Offline normalized-input replay. Fixtures below are host-constructed, never
// historical device trees. Acquisition/clock/normalized visual-node boundaries
// are substituted; replay does not run OCR or recognize the original pixels.
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <CoreFoundation/CoreFoundation.h>
#import "PGObservationTrace.h"
#import "PGStepScreen.h"
#import "PGOutsideGate.h"
#import "PGOverlayGate.h"
#import "PGImageGate.h"
#import "PGTransitionGate.h"
#import "PGEventLog.h"
#import "PGRecoveryLedger.h"
#import "PGExecutionPolicy.h"
#import "PGVisibilityEvidence.h"
#include <math.h>

// Thin test transport dispatch: compile this SAME capacity scenario against a
// frozen old production tree with no PGObservationTraceReader declaration or
// implementation. Its v1 writer must fail on real lost records, not a new API
// or linker error. New production always takes the real stateful decoder.
@protocol PGTraceTransportDecoding <NSObject>
- (NSDictionary *)decodeRecord:(id)record error:(NSError **)error;
@end
@protocol PGTraceFileReading <NSObject>
+ (NSArray *)recordsFromFile:(NSString *)path error:(NSError **)error;
@end
static id<PGTraceTransportDecoding> TraceTransport(void)
{
    return (id<PGTraceTransportDecoding>)[NSClassFromString(@"PGObservationTraceReader") new];
}

@implementation NSValue (PGHostCGPoint)
+ (NSValue *)valueWithCGPoint:(CGPoint)point { return [NSValue valueWithBytes:&point objCType:@encode(CGPoint)]; }
- (CGPoint)CGPointValue { CGPoint point; [self getValue:&point size:sizeof(point)]; return point; }
@end
@implementation PGStepSnapshot
@end
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wincomplete-implementation"
@implementation PGStepScreen
- (NSArray<PGElementNode *> *)explorationNodes {return self.nodes;}
- (PGStepSnapshot *)snapshotInApplication:(XCUIApplication *)application
{
    @throw [NSException exceptionWithName:@"UnexpectedDeviceRead" reason:@"Replay must supply recorded snapshots" userInfo:nil];
}
@end
#pragma clang diagnostic pop

static void Require(BOOL condition, NSString *reason)
{
    if(!condition) @throw [NSException exceptionWithName:@"TraceFailure" reason:reason userInfo:nil];
}
static BOOL Dict(id value) { return [value isKindOfClass:NSDictionary.class]; }
static BOOL Text(id value) { return [value isKindOfClass:NSString.class]; }
static BOOL IsBoolean(id value) { return [value isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID(); }
static BOOL Number(id value) { return [value isKindOfClass:NSNumber.class] && !IsBoolean(value) && isfinite([value doubleValue]); }
static id Clone(id value)
{
    NSData *data = [NSJSONSerialization dataWithJSONObject:value options:NSJSONWritingFragmentsAllowed error:NULL];
    return data ? [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers | NSJSONReadingFragmentsAllowed error:NULL] : nil;
}
static NSString *TempDirectory(void)
{
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:[@"observation-trace-" stringByAppendingString:NSUUID.UUID.UUIDString]];
    [[NSFileManager defaultManager] createDirectoryAtPath:path withIntermediateDirectories:YES attributes:nil error:NULL];
    return path;
}
static NSArray *ReadRecords(NSString *path, NSMutableArray *errors)
{
    Class reader = NSClassFromString(@"PGObservationTraceReader");
    if([reader respondsToSelector:@selector(recordsFromFile:error:)])
    {
        NSError *error = nil;
        NSArray *records = [(Class<PGTraceFileReading>)reader recordsFromFile:path error:&error];
        if(!records) [errors addObject:error.localizedDescription ?: @"invalid_trace_storage"];
        return records ?: @[];
    }
    NSDictionary *attributes = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:NULL];
    if(!attributes || [attributes fileSize] > 32 * 1024 * 1024) { [errors addObject:@"unreadable_or_oversized_trace"]; return @[]; }
    NSData *data = [NSData dataWithContentsOfFile:path];
    NSString *content = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if(!content) { [errors addObject:@"invalid_utf8"]; return @[]; }
    if(![content hasSuffix:@"\n"]) [errors addObject:@"missing_final_newline_or_partial_record"];
    NSMutableArray *records = [NSMutableArray array];
    id<PGTraceTransportDecoding> transport = TraceTransport();
    NSArray *lines = [content componentsSeparatedByString:@"\n"];
    for(NSUInteger i = 0; i < lines.count; i++)
    {
        @autoreleasepool {
        NSString *line = lines[i];
        if(i == lines.count - 1 && line.length == 0) continue;
        if(line.length == 0 || [line lengthOfBytesUsingEncoding:NSUTF8StringEncoding] + 1 > 2 * 1024 * 1024)
        { [errors addObject:@"empty_or_oversized_record"]; continue; }
        id record = [NSJSONSerialization JSONObjectWithData:[line dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL];
        if(!Dict(record)) { [errors addObject:[NSString stringWithFormat:@"invalid_json_line_%lu", (unsigned long)i + 1]]; continue; }
        NSError *transportError = nil;
        NSDictionary *expanded = transport ? [transport decodeRecord:record error:&transportError] : record;
        if(!expanded) { [errors addObject:transportError.localizedDescription ?: @"invalid_transport"]; break; }
        [records addObject:expanded];
        if(records.count > 20000) { [errors addObject:@"record_count_budget"]; break; }
        }
    }
    return records;
}

// Each access returns a separately decoded copy, including cached observations.
// Consumption is checked against the ordered snapshot+clock+ad_visual tape.
static BOOL Integer(id value);
static BOOL NonemptyText(id value);
static BOOL Keys(id value, NSArray *keys);
static void ValidateAdVisual(id payload, NSString *callID, NSString *gate, id observationID)
{
    Require(Keys(payload, @[@"call_id", @"gate", @"observation_id", @"node"]), @"invalid_ad_visual_fields");
    Require([gate isEqual:@"overlay"] && [payload[@"gate"] isEqual:gate] &&
        NonemptyText(payload[@"call_id"]) && [payload[@"call_id"] isEqual:callID], @"ad_visual_call_id_or_gate_mismatch");
    Require(NonemptyText(payload[@"observation_id"]) && [payload[@"observation_id"] isEqual:observationID],
        @"ad_visual_observation_generation_mismatch");
    id node = payload[@"node"];
    if(node == NSNull.null) return;
    Require(Keys(node, @[@"rect", @"label"]) && [node[@"label"] isEqual:@"Visual ad close"], @"invalid_ad_visual_node");
    id rect = node[@"rect"];
    Require([rect isKindOfClass:NSArray.class] && [rect count] == 4, @"invalid_ad_visual_rect");
    for(id component in rect)
        Require(Integer(component) && [component doubleValue] >= (double)NSIntegerMin &&
            [component doubleValue] < (double)NSIntegerMax, @"invalid_ad_visual_rect_component");
}
static PGElementNode *AdVisualNode(NSDictionary *fields)
{
    if((id)fields == NSNull.null) return nil;
    NSArray *rect = fields[@"rect"];
    PGElementNode *node = [PGElementNode new];
    node.type = @"Button"; node.identifier = @""; node.label = fields[@"label"];
    node.value = @""; node.controller = @""; node.path = @""; node.children = @[];
    node.rect = (PGElementRect){[rect[0] integerValue], [rect[1] integerValue], [rect[2] integerValue], [rect[3] integerValue]};
    node.visible = YES; node.interactive = YES; node.clickable = YES;
    node.visibility = [PGVisibilityEvidence evidenceFromFields:@{@"version": @1, @"basis": @"pixels", @"state": @"unknown"}];
    // No enabled/hit-test claim can be inferred from recorded visual geometry.
    return node;
}
@interface PGReplayTape : NSObject
@property NSArray<NSDictionary *> *accesses;
@property NSUInteger cursor;
@property NSString *callID;
@property NSString *gate;
@property id observationID;
- (NSDictionary *)take:(NSString *)kind;
@end
static BOOL GateClockSite(NSString *gate, id site)
{
    return ([gate isEqual:@"overlay"] && [site isEqual:@"ad_close_wait"]) ||
        ([gate isEqual:@"transition"] && [site isEqual:@"navigation_transition"]);
}
@implementation PGReplayTape
- (NSDictionary *)take:(NSString *)kind
{
    Require(self.cursor < self.accesses.count, [@"missing_recorded_access:" stringByAppendingString:kind]);
    NSDictionary *record = self.accesses[self.cursor++];
    Require([record[@"kind"] isEqual:kind], @"snapshot_clock_visual_access_order_mismatch");
    NSDictionary *payload = record[@"payload"];
    if([kind isEqual:@"snapshot"])
    {
        Require([payload[@"call_id"] isEqual:self.callID] && [payload[@"gate"] isEqual:self.gate], @"snapshot_call_id_or_gate_mismatch");
        Require([payload[@"observation_id"] isEqual:self.observationID], @"snapshot_observation_generation_mismatch");
        Require(IsBoolean(payload[@"reused"]), @"snapshot_reused_missing_or_invalid");
    }
    else if([kind isEqual:@"ad_visual"]) ValidateAdVisual(payload, self.callID, self.gate, self.observationID);
    else Require([kind isEqual:@"clock"] && GateClockSite(self.gate, payload[@"site"]), @"unexpected_gate_clock_site");
    return record;
}
@end
@interface PGReplayScreen : PGStepScreen
@property PGReplayTape *tape;
@end
@implementation PGReplayScreen
- (PGStepSnapshot *)snapshotInApplication:(XCUIApplication *)application
{
    NSDictionary *record = [self.tape take:@"snapshot"];
    NSError *error = nil;
    PGStepSnapshot *snapshot = [PGObservationTrace snapshotFromFields:record[@"payload"][@"snapshot"] error:&error];
    Require(snapshot != nil, error.localizedDescription ?: @"invalid_snapshot");
    if([self respondsToSelector:NSSelectorFromString(@"setSnapshotStructure:")] &&
       [snapshot respondsToSelector:NSSelectorFromString(@"structure")])
        [self setValue:[snapshot valueForKey:@"structure"] forKey:@"snapshotStructure"];
    return snapshot;
}
@end
@interface PGOverlayGate (PGVisualReplayBoundary)
- (BOOL)decideVisualAdClose:(PGOverlayDecision *)decision screen:(PGStepScreen *)screen nodes:(NSArray<PGElementNode *> *)nodes;
@end
@interface PGReplayOverlay : PGOverlayGate
@property PGReplayTape *tape;
@property BOOL recordsAdVisual;
@end
@implementation PGReplayOverlay
- (NSTimeInterval)observationUptime { return [[[self.tape take:@"clock"] objectForKey:@"uptime"] doubleValue]; }
- (PGElementNode *)visualAdCloseForScreen:(PGStepScreen *)screen
{
    if(!self.recordsAdVisual) return nil;
    Require([self.tape.observationID isEqual:screen.observationID], @"ad_visual_screen_generation_mismatch");
    return AdVisualNode([self.tape take:@"ad_visual"][@"payload"][@"node"]);
}
- (BOOL)decideVisualAdClose:(PGOverlayDecision *)decision screen:(PGStepScreen *)screen nodes:(NSArray<PGElementNode *> *)nodes
{
    // Legacy traces predate both the visual probe and its clock access. Keep
    // their nil-evidence path free of new accesses and new visual clicks.
    return self.recordsAdVisual ? [super decideVisualAdClose:decision screen:screen nodes:nodes] : NO;
}
@end
// Dynamic access keeps this test harness buildable against frozen pre-API code.
static void ReplayObserveIntegrity(PGExecutionPolicy *policy, PGStepScreen *screen)
{
    SEL observe = NSSelectorFromString(@"observeTreeIntegrity:");
    id integrity = [screen respondsToSelector:NSSelectorFromString(@"treeIntegrity")] ? [screen valueForKey:@"treeIntegrity"] : nil;
    if([policy respondsToSelector:observe])
        ((void (*)(id, SEL, id))[policy methodForSelector:observe])(policy, observe, integrity);
}
static BOOL ReplayIntegrityBlocked(PGExecutionPolicy *policy, NSString *act)
{
    PGOperate *probe = [PGOperate new]; probe.act = act;
    return [[policy denialForOperate:probe nodes:nil foreground:YES resolveElement:NO] isEqual:@"source_tree_invalid"];
}
static PGReplayScreen *ReplayScreen(id frame, PGReplayTape *tape)
{
    NSError *error = nil;
    PGStepScreen *decoded = [PGObservationTrace screenFromFrame:frame error:&error];
    Require(decoded != nil, error.localizedDescription ?: @"invalid_frame");
    PGReplayScreen *screen = [PGReplayScreen new];
    for(NSString *key in @[@"observationID", @"captureStartedAt", @"source", @"screenSize", @"nodes", @"pixelNodes", @"activity", @"pixelSize", @"fingerprint", @"outside", @"hierarchyInspected", @"hierarchyUnread", @"usePoints", @"correctionDone"])
        [screen setValue:[decoded valueForKey:key] forKey:key];
    if([decoded respondsToSelector:NSSelectorFromString(@"treeIntegrity")])
        [screen setValue:[decoded valueForKey:@"treeIntegrity"] forKey:@"treeIntegrity"];
    if([decoded respondsToSelector:NSSelectorFromString(@"snapshotStructure")])
        [screen setValue:[decoded valueForKey:@"snapshotStructure"] forKey:@"snapshotStructure"];
    screen.tape = tape;
    return screen;
}
// Only restart IDs assigned at the execution boundary are excluded from Gate
// comparisons. All other codec decision fields, nested paths and geometry match.
static NSDictionary *ComparableDecision(NSDictionary *decision)
{
    NSMutableDictionary *result = Clone(decision);
    if(Dict(result[@"operate"])) [(NSMutableDictionary *)result[@"operate"] removeObjectForKey:@"restartID"];
    return result;
}
static NSDictionary *ComparableEpisode(NSDictionary *event)
{
    NSMutableDictionary *result = [event mutableCopy];
    [result removeObjectsForKeys:@[@"episode_id", @"schema_version", @"task_id", @"timestamp", @"sequence", @"activity", @"uptime"]];
    return result;
}
// A memory-only sink for actual Gate output. Never initialize PGEventLog's
// file writer or invoke its recursive RecoveryLedger; Replay owns that ledger.
@interface PGReplayEventLog : PGEventLog
@property NSMutableArray<NSDictionary *> *formOutputs;
@property NSMutableArray<NSDictionary *> *transitionOutputs;
@property NSMutableArray<NSDictionary *> *transitionControls;
@property NSMutableDictionary<NSString *, NSNumber *> *otherEventCounts;
@property PGReplayTape *tape;
@end
@implementation PGReplayEventLog
- (instancetype)init
{
    if((self = [super init])) { _formOutputs = [NSMutableArray array]; _transitionOutputs = [NSMutableArray array]; _transitionControls = [NSMutableArray array]; _otherEventCounts = [NSMutableDictionary dictionary]; }
    return self;
}
- (void)recordEventType:(NSString *)type fields:(NSDictionary *)fields
{
    NSMutableDictionary *event = [fields mutableCopy] ?: [NSMutableDictionary dictionary];
    event[@"event_type"] = type;
    if([type isEqual:@"form_recovery"]) [self.formOutputs addObject:Clone(event)];
    else if([type isEqual:@"transition_readiness"]) [self.transitionOutputs addObject:Clone(event)];
    else self.otherEventCounts[type] = @([self.otherEventCounts[type] integerValue] + 1);
}
- (void)traceKind:(NSString *)kind payload:(NSDictionary *)payload
{
    if([kind isEqual:@"transition_interrupt"]) [self.transitionControls addObject:Clone(payload)];
}
- (NSTimeInterval)traceUptimeForSite:(NSString *)site
{
    NSDictionary *record = [self.tape take:@"clock"];
    Require([record[@"payload"][@"site"] isEqual:site], @"gate_clock_requested_site_mismatch");
    return [record[@"uptime"] doubleValue];
}
- (void)finish {}
@end
static BOOL Integer(id value) { return Number(value) && [value doubleValue] == [value integerValue]; }
static BOOL NonemptyText(id value) { return Text(value) && [value length] > 0; }
static BOOL NullableText(id value) { return value == NSNull.null || Text(value); }
static BOOL Keys(id value, NSArray *keys)
{
    return Dict(value) && [[NSSet setWithArray:[value allKeys]] isEqual:[NSSet setWithArray:keys]];
}
// Validate the diagnostic codec itself. Command parsing drops provenance and is
// deliberately unsuitable here; these facts never authorize a device action.
static BOOL ValidOperate(id fields)
{
    if(!Dict(fields) || !IsBoolean(fields[@"present"])) return NO;
    if(![fields[@"present"] boolValue]) return Keys(fields, @[@"present"]);
    NSMutableArray *keys = [@[@"present", @"act", @"pos", @"sid", @"aid", @"waitTime", @"throttle", @"name", @"text",
        @"queryIdentifier", @"queryText", @"exactTarget", @"path", @"restartSource", @"restartID", @"recoverySource"] mutableCopy];
    if(fields[@"preparedTapOffset"] != nil)
    {
        [keys addObject:@"preparedTapOffset"];
        id offset = fields[@"preparedTapOffset"];
        if(![offset isKindOfClass:NSArray.class] || [offset count] != 2) return NO;
        for(id value in offset) if(!Number(value) || [value doubleValue] < .25 || [value doubleValue] > .75) return NO;
    }
    if(!Keys(fields, keys)) return NO;
    for(NSString *key in @[@"act", @"sid", @"aid", @"name", @"text"]) if(!Text(fields[key])) return NO;
    for(NSString *key in @[@"queryIdentifier", @"queryText", @"restartSource", @"restartID", @"recoverySource"]) if(!NullableText(fields[key])) return NO;
    if(!Integer(fields[@"waitTime"]) || !Number(fields[@"throttle"]) || !IsBoolean(fields[@"exactTarget"])) return NO;
    if(![fields[@"pos"] isKindOfClass:NSArray.class] || [fields[@"pos"] count] != 4) return NO;
    for(id component in fields[@"pos"]) if(!Integer(component)) return NO;
    id path = fields[@"path"];
    if(path != NSNull.null) {
        if(![path isKindOfClass:NSArray.class]) return NO;
        for(id point in path) if(!Keys(point, @[@"x", @"y"]) || !Number(point[@"x"]) || !Number(point[@"y"])) return NO;
    }
    return YES;
}
static NSDictionary *ComparableOperate(NSDictionary *fields)
{
    NSMutableDictionary *result = [fields mutableCopy]; [result removeObjectForKey:@"restartID"]; return result;
}
static BOOL ExecutionOperatesAgree(NSDictionary *input, NSDictionary *result)
{
    NSDictionary *request = input[@"operate"];
    NSMutableDictionary *expected = [ComparableOperate(request) mutableCopy];
    // PGCommandPlayer fills only an unqualified, pathless swipe's empty bounds.
    // Preserve all other coordinates and provenance rather than ignoring pos.
    NSString *act = request[@"act"];
    NSArray *pos = request[@"pos"], *size = input[@"frame"][@"screenSize"];
    id path = request[@"path"];
    if(([act isEqual:@"SWIPE"] || [act hasPrefix:@"SWIPE_"]) &&
       !NonemptyText(request[@"queryIdentifier"]) && !NonemptyText(request[@"queryText"]) &&
       (path == NSNull.null || [path count] < 2) &&
       ([pos[2] integerValue] <= 0 || [pos[3] integerValue] <= 0) && ![pos isEqual:result[@"pos"]])
        expected[@"pos"] = @[@0, @0, @([size[0] integerValue]), @([size[1] integerValue])];
    if(![expected isEqual:ComparableOperate(result)]) return NO;
    if([request[@"restartID"] isEqual:result[@"restartID"]]) return YES;
    // Player resets the prior diagnostic ID, then assigns a fresh lifecycle ID.
    return [request[@"act"] isEqual:@"RESTART"] &&
        (result[@"restartID"] == NSNull.null || NonemptyText(result[@"restartID"]));
}
static NSDictionary *ComparableFormEvent(NSDictionary *event)
{
    NSMutableDictionary *result = [event mutableCopy];
    [result removeObjectsForKeys:@[@"schema_version", @"task_id", @"timestamp", @"sequence", @"activity", @"uptime"]];
    return result; // episode_id, stage, recovered and every semantic field remain.
}
static NSArray *FactKinds(void)
{
    return @[@"execution_input", @"execution_snapshot", @"execution_result", @"cache", @"capture_begin", @"capture_failure", @"startup_input", @"startup_result", @"startup_launch", @"step_end", @"process_result", @"cover_result", @"alert_result", @"stub_verdict", @"correction_result"];
}
static NSDictionary *Replay(NSArray *records, NSArray *parseErrors)
{
    NSMutableArray *errors = [parseErrors mutableCopy] ?: [NSMutableArray array];
    NSMutableArray *gateResults = [NSMutableArray array], *episodeResults = [NSMutableArray array], *pendingEpisodes = [NSMutableArray array];
    NSMutableDictionary *facts = [NSMutableDictionary dictionary], *decisions = [NSMutableDictionary dictionary];
    NSMutableDictionary *episodeIDs = [NSMutableDictionary dictionary], *reverseIDs = [NSMutableDictionary dictionary];
    NSMutableSet *feedbackIDs = [NSMutableSet set];
    NSMutableDictionary *executionInputs = [NSMutableDictionary dictionary], *executionResults = [NSMutableDictionary dictionary];
    NSMutableDictionary *executionResultTimes=[NSMutableDictionary new];
    BOOL paywallReturnClock=NO;
    NSMutableDictionary *gateExecutions = [NSMutableDictionary dictionary], *originalDecisions = [NSMutableDictionary dictionary];
    NSMutableDictionary *gateFrames = [NSMutableDictionary dictionary];
    NSMutableSet *executionSnapshots = [NSMutableSet set], *snapshotReadPhases = [NSMutableSet set];
    NSString *pendingExecution = nil, *lastGateCall = nil, *lastGateName = nil;
    NSMutableArray *formResults = [NSMutableArray array], *coverResults = [NSMutableArray array], *transitionResults = [NSMutableArray array];
    NSMutableSet *transitionExecutions = [NSMutableSet set];
    NSMutableSet *coverExecutionObservations = [NSMutableSet set];
    NSMutableSet *outsideGateExecutions = [NSMutableSet set];
    NSMutableSet *integrityDeniedExecutions = [NSMutableSet set];
    NSString *captureObservation = nil;
    id captureStartedUptime = nil;
    PGStepSnapshot *coverSnapshot = nil;
    PGStepScreen *coverFrame = nil;
    NSMutableDictionary *factEvents = [NSMutableDictionary dictionary];
    PGReplayEventLog *gateLog = [PGReplayEventLog new];
    NSMutableDictionary *snapshotSources = [NSMutableDictionary dictionary];
    PGReplayOverlay *overlay = [PGReplayOverlay new];
    PGOutsideGate *outside = [PGOutsideGate new];
    PGImageGate *image = [PGImageGate new];
    PGTransitionGate *transition = [[PGTransitionGate alloc] initWithClock:^NSTimeInterval {
        return [gateLog traceUptimeForSite:@"navigation_transition"];
    }];
    overlay.eventLog = gateLog; outside.eventLog = gateLog; image.eventLog = gateLog; transition.eventLog = gateLog;
    PGExecutionPolicy *execution = [[PGExecutionPolicy alloc] initWithAllowsRestart:YES];
    PGRecoveryLedger *ledger = [PGRecoveryLedger new];
    PGReplayScreen *activeScreen = nil;
    PGOverlayDecision *activeDecision = nil;
    NSString *activeCall = nil, *activeGate = nil;
    NSString *taskID = nil;
    NSInteger sequence = 0;
    NSUInteger steps = 0, frames = 0, snapshots = 0, visuals = 0, events = 0, interrupts = 0;
    BOOL footer = NO;
    for(NSUInteger i = 0; i < records.count; i++)
    {
        @autoreleasepool {
        @try {
            NSDictionary *record = records[i], *p = record[@"payload"];
            Require(Dict(record) && Dict(p) && Text(record[@"kind"]), @"invalid_record_envelope");
            Require(Number(record[@"trace_version"]) && [record[@"trace_version"] isEqual:@1], @"unsupported_or_missing_trace_version");
            Require(Text(record[@"task_id"]) && [record[@"task_id"] length] > 0, @"missing_task_identity");
            if(i == 0) taskID = record[@"task_id"];
            Require([record[@"task_id"] isEqual:taskID], @"mixed_task_identity");
            Require(Number(record[@"sequence"]) && [record[@"sequence"] doubleValue] == [record[@"sequence"] integerValue] && [record[@"sequence"] integerValue] == sequence + 1, @"sequence_gap_or_duplicate");
            sequence = [record[@"sequence"] integerValue];
            Require(Number(record[@"uptime"]) && [record[@"uptime"] doubleValue] >= 0, @"invalid_uptime");
            NSString *kind = record[@"kind"];
            Require(!footer, @"record_after_footer");
            Require(i != 0 || [kind isEqual:@"trace_header"], @"missing_first_header");
            if([kind isEqual:@"trace_header"])
            {
                Require(i == 0 && [p[@"trace_version"] isEqual:@1], @"duplicate_or_unsupported_header");
                Require([p[@"taskID"] isEqual:taskID], @"header_task_identity_mismatch");
                id visualVersion = p[@"ad_visual_close_version"];
                Require(visualVersion == nil || (Integer(visualVersion) && [visualVersion isEqual:@1]), @"unsupported_ad_visual_close_version");
                overlay.recordsAdVisual = visualVersion != nil;
                id paywallVersion=p[@"paywall_exit_version"];
                Require(paywallVersion==nil || (Integer(paywallVersion) && [paywallVersion isEqual:@1]), @"unsupported_paywall_exit_version");
                paywallReturnClock=paywallVersion!=nil;
            }
            else if([kind isEqual:@"trace_end"])
            {
                footer = YES;
                Require(IsBoolean(p[@"complete"]) && [p[@"complete"] boolValue], @"footer_incomplete");
                Require(activeCall == nil, @"unclosed_gate_at_footer");
                Require(pendingExecution == nil, @"missing_execution_result_at_footer");
                Require(gateLog.formOutputs.count == 0, @"missing_recorded_form_recovery_outputs");
                Require(gateLog.transitionOutputs.count == 0, @"missing_recorded_transition_readiness_outputs");
                Require(!p[@"rejected_records"] || [p[@"rejected_records"] unsignedIntegerValue] == 0, @"footer_has_rejected_records");
            }
            else if([kind isEqual:@"gap"]) Require(NO, @"explicit_gap");
            else if([kind isEqual:@"capture_failure"]) Require(NO, @"capture_failure_in_trace");
            else if([kind isEqual:@"step"])
            {
                Require(activeCall == nil, @"step_inside_gate");
                [overlay beginStep]; [execution beginStep]; steps++;
                captureObservation = nil; coverSnapshot = nil; coverFrame = nil;
                captureStartedUptime = nil;
                lastGateCall = nil; lastGateName = nil;
            }
            else if([kind isEqual:@"capture_begin"])
            {
                Require(NonemptyText(p[@"observation_id"]), @"missing_capture_observation");
                captureObservation = p[@"observation_id"]; coverSnapshot = nil; coverFrame = nil;
                captureStartedUptime = p[@"capture_started_uptime"];
                lastGateCall = nil; lastGateName = nil;
                facts[kind] = @([facts[kind] integerValue] + 1);
            }
            else if([kind isEqual:@"frame"])
            {
                Require(Text(p[@"stage"]) && [PGObservationTrace screenFromFrame:p[@"frame"] error:NULL] != nil, @"invalid_staged_frame"); frames++;
                if([p[@"stage"] isEqual:@"capture_end"]) coverFrame = [PGObservationTrace screenFromFrame:p[@"frame"] error:NULL];
            }
            else if([kind isEqual:@"gate_input"])
            {
                Require(steps > 0 && activeCall == nil, @"gate_without_step_or_nested_gate");
                NSString *gate = p[@"gate"], *call = p[@"call_id"];
                Require(Text(call) && call.length > 0 && !decisions[call], @"invalid_or_duplicate_gate_call_id");
                Require([@[@"outside", @"overlay", @"image", @"transition"] containsObject:gate ?: NSNull.null], @"unsupported_gate");
                PGReplayTape *tape = [PGReplayTape new]; tape.callID = call; tape.gate = gate;
                NSMutableArray *accesses = [NSMutableArray array];
                BOOL found = NO;
                for(NSUInteger j = i + 1; j < records.count; j++)
                {
                    NSDictionary *next = records[j];
                    if([next[@"kind"] isEqual:@"gate_result"]) { found = YES; break; }
                    Require(![@[@"gate_input", @"step", @"trace_end"] containsObject:next[@"kind"] ?: NSNull.null], @"missing_gate_result");
                    if([@[@"snapshot", @"clock", @"ad_visual"] containsObject:next[@"kind"] ?: NSNull.null]) [accesses addObject:next];
                }
                Require(found, @"missing_gate_result");
                tape.accesses = accesses;
                PGReplayScreen *screen = ReplayScreen(p[@"frame"], tape);
                // ReadRecords owns immutable transport graphs. Preserve sharing
                // here too; cloning per Gate defeats bounded reference storage.
                gateFrames[call] = p[@"frame"];
                ReplayObserveIntegrity(execution, screen);
                tape.observationID = screen.observationID ?: NSNull.null;
                overlay.tape = tape; gateLog.tape = tape;
                PGOverlayDecision *decision = [gate isEqual:@"outside"] ? [outside decisionForScreen:screen] :
                    ([gate isEqual:@"overlay"] ? [overlay decisionForScreen:screen application:nil] :
                    ([gate isEqual:@"transition"] ? [transition decisionForScreen:screen application:nil] : [image decisionForScreen:screen application:nil]));
                Require(tape.cursor == accesses.count, @"unused_recorded_snapshot_clock_or_visual_access");
                activeCall = call; activeGate = gate; activeScreen = screen; activeDecision = decision;
                decisions[call] = decision;
                originalDecisions[call] = Clone([PGObservationTrace fieldsForDecision:decision]);
                [execution observeDecision:decision scene:[gate isEqual:@"transition"] ? @"navigation_transition" : gate];
            }
            else if([kind isEqual:@"gate_result"])
            {
                Require(activeCall && [p[@"call_id"] isEqual:activeCall] && [p[@"gate"] isEqual:activeGate], @"gate_result_call_id_or_gate_mismatch");
                NSDictionary *actual = [PGObservationTrace fieldsForDecision:activeDecision];
                BOOL decisionMatch = Dict(p[@"decision"]) && [ComparableDecision(actual) isEqual:ComparableDecision(p[@"decision"])];
                BOOL outsideMatch = IsBoolean(p[@"outside_after"]) && [p[@"outside_after"] boolValue] == activeScreen.outside;
                BOOL frameMatch = !p[@"frame"] || ([PGObservationTrace screenFromFrame:p[@"frame"] error:NULL] && [[PGObservationTrace frameForScreen:activeScreen] isEqual:p[@"frame"]]);
                [gateResults addObject:@{@"call_id": activeCall, @"gate": activeGate, @"decision_match": @(decisionMatch), @"outside_after_match": @(outsideMatch), @"post_frame_match": @(frameMatch), @"actual": actual, @"expected": p[@"decision"] ?: @{}, @"passed": @(decisionMatch && outsideMatch && frameMatch)}];
                lastGateCall = activeCall; lastGateName = activeGate;
                activeCall = nil; activeGate = nil; activeScreen = nil; activeDecision = nil;
                Require(decisionMatch && outsideMatch && frameMatch, @"gate_result_mismatch");
            }
            else if([kind isEqual:@"snapshot"])
            {
                Require([PGObservationTrace snapshotFromFields:p[@"snapshot"] error:NULL] != nil && IsBoolean(p[@"reused"]), @"invalid_snapshot_record");
                if(activeCall) Require([p[@"call_id"] isEqual:activeCall] && [p[@"gate"] isEqual:activeGate], @"snapshot_wrong_call_id");
                else { Require([p[@"call_id"] isEqual:@""] && [p[@"gate"] isEqual:@""], @"orphan_snapshot_call_id"); facts[@"snapshot_outside_gate"] = @([facts[@"snapshot_outside_gate"] integerValue] + 1); }
                NSString *snapshotID = p[@"snapshot_id"];
                Require(Text(snapshotID) && snapshotID.length > 0, @"missing_snapshot_id");
                NSDictionary *source = snapshotSources[snapshotID];
                Require(NonemptyText(p[@"observation_id"]), @"missing_snapshot_observation_id");
                if([p[@"reused"] boolValue]) {
                    Require(source && [source[@"snapshot"] isEqual:p[@"snapshot"]], @"unrecorded_or_changed_snapshot_reuse");
                    Require([source[@"observation_id"] isEqual:p[@"observation_id"]], @"snapshot_reuse_crosses_observation_generation");
                }
                else { Require(source == nil, @"duplicate_snapshot_first_read"); snapshotSources[snapshotID] = @{@"snapshot": p[@"snapshot"], @"observation_id": p[@"observation_id"]}; }
                if(captureObservation && [p[@"observation_id"] isEqual:captureObservation])
                    coverSnapshot = [PGObservationTrace snapshotFromFields:p[@"snapshot"] error:NULL];
                snapshots++;
            }
            else if([kind isEqual:@"ad_visual"])
            {
                Require(overlay.recordsAdVisual && activeCall != nil, @"ad_visual_without_capability_or_active_gate");
                ValidateAdVisual(p, activeCall, activeGate, activeScreen.observationID ?: NSNull.null);
                visuals++;
            }
            else if([kind isEqual:@"clock"])
            {
                if(activeCall) Require(GateClockSite(activeGate, p[@"site"]), @"invalid_gate_clock");
                else { Require([p[@"site"] isEqual:@"startup"], @"unsupported_clock_site"); facts[@"startup_clock"] = @([facts[@"startup_clock"] integerValue] + 1); }
            }
            else if([kind isEqual:@"transition_interrupt"])
            {
                Require(activeCall == nil && pendingExecution == nil && Keys(p, @[@"scene"]) &&
                    [@[@"outside", @"overlay", @"image"] containsObject:p[@"scene"] ?: NSNull.null], @"invalid_transition_interrupt");
                PGOverlayDecision *knownDecision = lastGateCall ? decisions[lastGateCall] : nil;
                BOOL knownGate = knownDecision && [lastGateName isEqual:p[@"scene"]] &&
                    [@[@"outside", @"overlay", @"image"] containsObject:lastGateName] &&
                    knownDecision.action != PGOverlayActionNone &&
                    ([lastGateName isEqual:@"outside"] || knownDecision.outcomeScene.length > 0);
                BOOL coveredCapture = [p[@"scene"] isEqual:@"outside"] && captureObservation && coverFrame &&
                    [coverFrame.observationID isEqual:captureObservation] && coverFrame.outside &&
                    Number(captureStartedUptime) && [captureStartedUptime doubleValue] == coverFrame.captureStartedAt;
                Require(knownGate || coveredCapture, @"transition_interrupt_without_current_known_scene");
                if(coveredCapture) [transition interruptForScene:p[@"scene"]];
                else [transition interruptForDecision:knownDecision scene:p[@"scene"]];
                Require(gateLog.transitionControls.count == 1 && [gateLog.transitionControls.firstObject isEqual:p],
                    @"transition_interrupt_without_active_hold");
                [gateLog.transitionControls removeObjectAtIndex:0];
                interrupts++;
            }
            else if([kind isEqual:@"execution_input"])
            {
                NSString *identifier = p[@"execution_id"];
                Require(activeCall == nil && pendingExecution == nil, @"nested_execution_input");
                Require(NonemptyText(identifier) && !executionInputs[identifier], @"missing_or_duplicate_execution_id");
                Require(Keys(p, @[@"execution_id", @"operate", @"frame", @"scene", @"protected", @"allows_restart", @"resolve_element", @"timeout_ms"]), @"invalid_execution_input_schema");
                Require(ValidOperate(p[@"operate"]), @"invalid_execution_input_operate");
                PGStepScreen *executionFrame = [PGObservationTrace screenFromFrame:p[@"frame"] error:NULL];
                Require(executionFrame && Text(p[@"scene"]) &&
                    IsBoolean(p[@"protected"]) && IsBoolean(p[@"allows_restart"]) && IsBoolean(p[@"resolve_element"]) && Integer(p[@"timeout_ms"]), @"invalid_execution_input_fields");
                ReplayObserveIntegrity(execution, executionFrame);
                BOOL integrityBlocked = ReplayIntegrityBlocked(execution, p[@"operate"][@"act"]);
                BOOL integrityQuarantine = integrityBlocked && [p[@"scene"] isEqual:@"source_tree_invalid"] &&
                    [p[@"protected"] boolValue];
                if(integrityBlocked) [integrityDeniedExecutions addObject:identifier];
                // Cover dismissal is a new production permit tied to this
                // capture, not an execution of an older transition decision.
                // Select this path from current evidence as well as the request:
                // changing scene/aid cannot turn a covering page into ordinary
                // execution, and scene alone cannot manufacture a cover permit.
                BOOL currentCover = lastGateCall == nil && coverFrame &&
                    [coverFrame.observationID isEqual:captureObservation] &&
                    (coverFrame.outside || coverFrame.hierarchyUnread);
                PGOverlayDecision *outsideDecision = lastGateCall && [lastGateName isEqual:@"outside"] ? decisions[lastGateCall] : nil;
                BOOL gateOwnedOutside = outsideDecision.action == PGOverlayActionOperate && outsideDecision.operate != nil;
                if(gateOwnedOutside)
                {
                    // A share sheet's Gate can issue the same DISMISS marker as
                    // AppWatch's cover return. Bind its actual recomputed permit
                    // instead of inferring the origin from the marker string.
                    NSDictionary *gateFrame = gateFrames[lastGateCall];
                    Require(captureObservation && [coverFrame.observationID isEqual:captureObservation] &&
                        [gateFrame[@"observationID"] isEqual:captureObservation] &&
                        [gateFrame[@"captureStartedAt"] doubleValue] == coverFrame.captureStartedAt &&
                        (!captureStartedUptime || (Number(captureStartedUptime) &&
                            [captureStartedUptime doubleValue] == coverFrame.captureStartedAt)),
                        @"outside_gate_capture_generation_mismatch");
                    Require([p[@"scene"] isEqual:@"outside"] && [p[@"protected"] boolValue] &&
                        ![p[@"resolve_element"] boolValue] && [p[@"allows_restart"] boolValue] == execution.allowsRestart &&
                        [ComparableOperate(originalDecisions[lastGateCall][@"operate"]) isEqual:ComparableOperate(p[@"operate"])],
                        @"outside_gate_execution_does_not_match_recomputed_gate");
                    Require(![outsideGateExecutions containsObject:lastGateCall], @"outside_gate_decision_executed_twice");
                    NSString *integrityDenial = [execution denialForOperate:outsideDecision.operate nodes:nil foreground:YES resolveElement:NO];
                    Require(integrityBlocked ? [integrityDenial isEqual:@"source_tree_invalid"] : integrityDenial == nil, @"outside_gate_execution_policy_denied");
                    [outsideGateExecutions addObject:lastGateCall];
                }
                else if(!integrityQuarantine && (currentCover || ([p[@"scene"] isEqual:@"outside"] && [p[@"operate"][@"aid"] isEqual:@"DISMISS"])))
                {
                    Require(currentCover, @"cover_return_without_current_protected_capture");
                    Require([p[@"scene"] isEqual:@"outside"], @"cover_return_scene_mismatch");
                    Require([p[@"protected"] boolValue] && ![p[@"resolve_element"] boolValue], @"cover_return_not_coordinate_only_protected");
                    Require([coverFrame.source isEqual:@"stub"] || coverSnapshot, @"missing_cover_return_snapshot");
                    // Legacy captures have no structural source metadata. New
                    // metadata must belong to this capture, never a prior poll.
                    Require(!coverSnapshot.navigationOnly || [coverSnapshot.sourceObservationID isEqual:captureObservation],
                        @"cover_return_snapshot_source_generation_mismatch");
                    Require(!captureStartedUptime || (Number(captureStartedUptime) &&
                        [captureStartedUptime doubleValue] == coverFrame.captureStartedAt), @"cover_return_capture_time_mismatch");
                    Require(![coverExecutionObservations containsObject:captureObservation], @"cover_capture_executed_twice");
                    PGOperate *recomputed = [outside dismissCoveringScreen:coverFrame.screenSize snapshot:coverSnapshot];
                    NSDictionary *actual = [PGObservationTrace fieldsForOperate:recomputed];
                    BOOL equal = [ComparableOperate(actual) isEqual:ComparableOperate(p[@"operate"])];
                    [coverResults addObject:@{@"execution_id": identifier, @"passed": @(equal),
                        @"observation_id": captureObservation, @"actual": actual, @"expected": p[@"operate"]}];
                    Require(equal, @"cover_return_decision_mismatch");
                    [execution authorizeCoverDismissal:recomputed];
                    NSString *integrityDenial = [execution denialForOperate:recomputed nodes:@[] foreground:YES resolveElement:NO];
                    Require(integrityBlocked ? [integrityDenial isEqual:@"source_tree_invalid"] : integrityDenial == nil, @"cover_return_policy_denied");
                    [coverExecutionObservations addObject:captureObservation];
                }
                // A forged request/result pair cannot authorize a BACK which the
                // production transition gate did not issue. Reuse the production
                // decision object: ExecutionPolicy seals identity and all fields.
                if([execution.scene isEqual:@"navigation_transition"] || [p[@"scene"] isEqual:@"navigation_transition"] || [p[@"scene"] isEqual:@"transition"])
                {
                    PGOverlayDecision *decision = lastGateCall ? decisions[lastGateCall] : nil;
                    Require(decision && execution.protectedScene && [execution.scene isEqual:@"navigation_transition"] &&
                        [p[@"scene"] isEqual:execution.scene] && [p[@"protected"] boolValue] &&
                        [p[@"allows_restart"] boolValue] == execution.allowsRestart &&
                        [ComparableOperate(originalDecisions[lastGateCall][@"operate"]) isEqual:ComparableOperate(p[@"operate"])],
                        @"transition_execution_does_not_match_recomputed_gate");
                    Require(![transitionExecutions containsObject:lastGateCall], @"transition_decision_executed_twice");
                    NSString *integrityDenial = [execution denialForOperate:decision.operate nodes:nil foreground:YES resolveElement:[p[@"resolve_element"] boolValue]];
                    Require(integrityBlocked ? [integrityDenial isEqual:@"source_tree_invalid"] : integrityDenial == nil, @"transition_execution_policy_denied");
                    [transitionExecutions addObject:lastGateCall];
                }
                executionInputs[identifier] = p; pendingExecution = identifier;
                if(lastGateCall && ![feedbackIDs containsObject:lastGateCall] &&
                   [ComparableOperate(originalDecisions[lastGateCall][@"operate"]) isEqual:ComparableOperate(p[@"operate"])])
                    gateExecutions[lastGateCall] = identifier;
                facts[kind] = @([facts[kind] integerValue] + 1);
            }
            else if([kind isEqual:@"execution_snapshot"])
            {
                NSString *identifier = p[@"execution_id"];
                Require(NonemptyText(identifier) && [identifier isEqual:pendingExecution] && executionInputs[identifier] &&
                    !executionResults[identifier] && ![executionSnapshots containsObject:identifier], @"orphan_duplicate_or_late_execution_snapshot");
                Require([snapshotReadPhases containsObject:identifier], @"execution_snapshot_without_read_phase");
                Require(Keys(p, @[@"execution_id", @"snapshot"]) &&
                    [PGObservationTrace snapshotFromFields:p[@"snapshot"] error:NULL], @"invalid_execution_snapshot_schema");
                [executionSnapshots addObject:identifier]; facts[kind] = @([facts[kind] integerValue] + 1);
            }
            else if([kind isEqual:@"execution_result"])
            {
                NSString *identifier = p[@"execution_id"];
                Require(NonemptyText(identifier) && [identifier isEqual:pendingExecution] && executionInputs[identifier] && !executionResults[identifier], @"unpaired_or_duplicate_execution_result");
                Require(Keys(p, @[@"execution_id", @"result", @"result_name", @"operate"]) && ValidOperate(p[@"operate"]), @"invalid_execution_result_schema");
                NSArray *names = @[@"success", @"target_not_found", @"execution_failed", @"skipped"];
                Require(Integer(p[@"result"]) && [p[@"result"] integerValue] >= 0 && [p[@"result"] integerValue] < (NSInteger)names.count, @"invalid_execution_result_enum_or_name");
                NSInteger value = [p[@"result"] integerValue];
                Require(![integrityDeniedExecutions containsObject:identifier] || value == 3,
                    @"source_tree_invalid_execution_not_skipped");
                BOOL restart = [p[@"operate"][@"act"] caseInsensitiveCompare:@"RESTART"] == NSOrderedSame;
                NSArray *allowedNames = value == 0 ? (restart ? @[@"intentional", @"intentional_not_foreground"] : @[@"success", @"app_not_foreground"]) : @[names[value]];
                Require([allowedNames containsObject:p[@"result_name"] ?: NSNull.null], @"invalid_execution_result_enum_or_name");
                Require(ExecutionOperatesAgree(executionInputs[identifier], p[@"operate"]), @"execution_result_operate_mismatch");
                Require(![snapshotReadPhases containsObject:identifier] || [executionSnapshots containsObject:identifier], @"missing_required_execution_snapshot");
                executionResults[identifier] = p; pendingExecution = nil; facts[kind] = @([facts[kind] integerValue] + 1);
                executionResultTimes[identifier]=record[@"uptime"];
            }
            else if([kind isEqual:@"gate_feedback"])
            {
                NSString *call = p[@"call_id"];
                Require(activeCall == nil && Text(call) && decisions[call] && ![feedbackIDs containsObject:call] && IsBoolean(p[@"succeeded"]), @"invalid_gate_feedback_call_id_or_duplicate");
                NSString *identifier = gateExecutions[call];
                NSDictionary *result = identifier ? executionResults[identifier] : nil;
                Require(result && [originalDecisions[call][@"operate"][@"present"] boolValue] &&
                    [ComparableOperate(originalDecisions[call][@"operate"]) isEqual:ComparableOperate(executionInputs[identifier][@"operate"])] &&
                    [p[@"succeeded"] boolValue] == ([result[@"result"] integerValue] == 0), @"gate_feedback_without_matching_prior_execution_result");
                id returned=p[@"returned_at"];
                Require((!paywallReturnClock && returned==nil) || (Number(returned) &&
                    [returned doubleValue]>=[executionResultTimes[identifier] doubleValue] &&
                    [returned doubleValue]<=[record[@"uptime"] doubleValue]), @"invalid_gate_feedback_returned_at");
                Require(!paywallReturnClock || [call isEqual:lastGateCall], @"cancelled_gate_feedback");
                BOOL consumed=[overlay noteDecision:decisions[call] succeeded:[p[@"succeeded"] boolValue]
                    returnedAt:returned ? [returned doubleValue] : NAN];
                Require(!paywallReturnClock || consumed, @"cancelled_gate_feedback");
                [feedbackIDs addObject:call];
            }
            else if([kind isEqual:@"event"])
            {
                Require(Text(p[@"event_type"]) && Number(p[@"uptime"]) && [p[@"uptime"] isEqual:record[@"uptime"]], @"event_ledger_clock_mismatch");
                if([p[@"event_type"] isEqual:@"action_phase"] && [p[@"phase"] isEqual:@"resolve_snapshot"])
                {
                    Require(pendingExecution != nil && ![snapshotReadPhases containsObject:pendingExecution], @"orphan_or_duplicate_snapshot_read_phase");
                    [snapshotReadPhases addObject:pendingExecution];
                }
                if([p[@"event_type"] isEqual:@"interior_point"] && [p[@"phase"] isEqual:@"revalidate"])
                {
                    NSDictionary *input=pendingExecution ? executionInputs[pendingExecution] : nil;
                    NSArray *offset=input[@"operate"][@"preparedTapOffset"], *point=p[@"point"];
                    Require(input && [p[@"execution_id"] isEqual:pendingExecution] &&
                        [input[@"scene"] isEqual:@"ordinary"] && ![input[@"protected"] boolValue] &&
                        [input[@"resolve_element"] boolValue] && [input[@"operate"][@"act"] isEqual:@"CLICK"] &&
                        [input[@"operate"][@"exactTarget"] boolValue] && [offset isKindOfClass:NSArray.class] && offset.count==2 &&
                        [offset isEqual:p[@"offset"]] && [point isKindOfClass:NSArray.class] && point.count==2 &&
                        Number(point[0]) && Number(point[1]) && IsBoolean(p[@"actual_receiver_known"]) && ![p[@"actual_receiver_known"] boolValue],
                        @"invalid_interior_snapshot_read_phase");
                    Require(![snapshotReadPhases containsObject:pendingExecution], @"orphan_or_duplicate_snapshot_read_phase");
                    [snapshotReadPhases addObject:pendingExecution];
                }
                if([p[@"event_type"] isEqual:@"task_start"])
                {
                    Require(events == 0 && IsBoolean(p[@"allows_restart"]), @"invalid_task_start_policy");
                    overlay.allowsRestart = [p[@"allows_restart"] boolValue];
                    execution = [[PGExecutionPolicy alloc] initWithAllowsRestart:overlay.allowsRestart];
                }
                if([p[@"event_type"] isEqual:@"recovery_episode"])
                {
                    Require(pendingEpisodes.count > 0, @"unexpected_recorded_recovery_episode");
                    NSDictionary *actual = pendingEpisodes.firstObject;
                    [pendingEpisodes removeObjectAtIndex:0];
                    NSString *original = p[@"episode_id"], *replacement = actual[@"episode_id"];
                    Require(Text(original) && original.length && Text(replacement), @"invalid_episode_uuid");
                    BOOL idMatch = (!episodeIDs[original] || [episodeIDs[original] isEqual:replacement]) && (!reverseIDs[replacement] || [reverseIDs[replacement] isEqual:original]);
                    episodeIDs[original] = replacement; reverseIDs[replacement] = original;
                    BOOL match = idMatch && [ComparableEpisode(actual) isEqual:ComparableEpisode(p)];
                    [episodeResults addObject:@{@"index": @(episodeResults.count), @"expected": ComparableEpisode(p), @"actual": ComparableEpisode(actual), @"episode_id_mapping_match": @(idMatch), @"passed": @(match)}];
                    Require(match, @"recovery_episode_field_mismatch");
                }
                if([p[@"event_type"] isEqual:@"form_recovery"])
                {
                    Require(gateLog.formOutputs.count > 0, @"unexpected_recorded_form_recovery_output");
                    NSDictionary *actual = gateLog.formOutputs.firstObject;
                    BOOL match = [actual isEqual:ComparableFormEvent(p)] && (!p[@"recovered"] || IsBoolean(p[@"recovered"]));
                    [formResults addObject:@{@"index": @(formResults.count), @"expected": ComparableFormEvent(p), @"actual": actual, @"passed": @(match)}];
                    Require(match, @"form_recovery_field_or_order_mismatch");
                    [gateLog.formOutputs removeObjectAtIndex:0];
                }
                else if([p[@"event_type"] isEqual:@"transition_readiness"])
                {
                    Require(gateLog.transitionOutputs.count > 0, @"unexpected_recorded_transition_readiness_output");
                    NSDictionary *actual = gateLog.transitionOutputs.firstObject;
                    BOOL match = [actual isEqual:ComparableFormEvent(p)];
                    [transitionResults addObject:@{@"index": @(transitionResults.count), @"actual": actual,
                        @"expected": ComparableFormEvent(p), @"passed": @(match)}];
                    Require(match, @"transition_readiness_field_or_order_mismatch");
                    [gateLog.transitionOutputs removeObjectAtIndex:0];
                }
                else if(![p[@"event_type"] isEqual:@"recovery_episode"])
                    factEvents[p[@"event_type"]] = @([factEvents[p[@"event_type"]] integerValue] + 1);
                // Derived events are consumed too: they can trigger the production
                // time budget at their own persisted clock, just as PGEventLog does.
                [pendingEpisodes addObjectsFromArray:[ledger consumeEvent:p uptime:[p[@"uptime"] doubleValue]]]; events++;
            }
            else if([kind isEqual:@"step_end"])
            {
                lastGateCall = nil; lastGateName = nil; captureObservation = nil; coverFrame = nil;
                facts[kind] = @([facts[kind] integerValue] + 1);
            }
            else if([FactKinds() containsObject:kind]) facts[kind] = @([facts[kind] integerValue] + 1);
            else Require(NO, [@"unsupported_kind:" stringByAppendingString:kind]);
        } @catch(NSException *exception) {
            [errors addObject:@{@"record_index": @(i), @"reason": exception.reason ?: exception.name}];
            // Continuing after a missing input could fabricate state for later Gates.
            break;
        }
        }
    }
    if(!footer) [errors addObject:@"missing_footer"];
    if(activeCall) [errors addObject:@"unclosed_gate"];
    if(pendingExecution) [errors addObject:@"missing_execution_result"];
    if(gateLog.formOutputs.count) [errors addObject:@"missing_recorded_form_recovery_outputs"];
    if(gateLog.transitionOutputs.count) [errors addObject:@"missing_recorded_transition_readiness_outputs"];
    if(pendingEpisodes.count) [errors addObject:@"missing_recorded_recovery_episode_outputs"];
    BOOL passed = errors.count == 0;
    return @{@"trace_version": @1, @"mode": @"offline_normalized_input_replay", @"complete": @(passed), @"passed": @(passed), @"errors": errors,
        @"gate_calls_replayed": @(gateResults.count), @"gate_results": gateResults,
        @"cover_returns_replayed": @(coverResults.count), @"cover_return_results": coverResults,
        @"outside_gate_executions_bound": @(outsideGateExecutions.count),
        @"ledger_events_consumed": @(events), @"ledger_episode_results": episodeResults, @"ledger_unmatched_outputs": @(pendingEpisodes.count),
        @"ledger_episode_uuid_policy": @"bijective remapping of episode_id only; original restart_id retained",
        @"decision_fields_ignored": @[@"operate.restartID"], @"steps_replayed": @(steps), @"frames_validated": @(frames), @"snapshot_accesses_recorded": @(snapshots),
        @"ad_visual_close_version": overlay.recordsAdVisual ? @1 : (id)NSNull.null, @"ad_visual_inputs_recorded": @(visuals),
        @"fact_only_component_types": FactKinds(), @"fact_only_record_counts": facts,
        @"execution_inputs_validated": @(executionInputs.count), @"execution_results_validated": @(executionResults.count),
        @"execution_snapshots_validated": @(executionSnapshots.count), @"execution_snapshot_read_phases": @(snapshotReadPhases.count),
        @"form_event_results": formResults, @"form_unmatched_outputs": @(gateLog.formOutputs.count),
        @"transition_event_results": transitionResults, @"transition_unmatched_outputs": @(gateLog.transitionOutputs.count),
        @"transition_executions_bound": @(transitionExecutions.count),
        @"transition_interrupts_replayed": @(interrupts),
        @"fact_only_event_types": [factEvents.allKeys sortedArrayUsingSelector:@selector(compare:)], @"fact_only_event_counts": factEvents,
        @"gate_fact_only_event_types": @[@"image_preview", @"review_prompt", @"paywall", @"ad_close"],
        @"gate_fact_only_output_counts": gateLog.otherEventCounts,
        @"not_recomputed": @[@"startup", @"device_execution", @"pixel_algorithms", @"OCR", @"PGSnapshotTree_visibility", @"system_alerts", @"scheduler", @"model_selection"],
        @"scope": @"production Outside/Overlay/Image/Transition Gates, evidence-bound transition interrupts and current-snapshot cover return decisions, ordered form_recovery/transition_readiness outputs and RecoveryLedger; execution inputs/snapshots/results validated as facts, transition requests bound to recomputed decisions, never device execution"};
}

@interface PGFixtureLog : PGEventLog
@end
static NSDictionary *TraceRawStructure(NSString *generation);
@implementation PGFixtureLog
- (NSTimeInterval)currentUptime { return PGTestUptime; }
@end
@interface PGFixtureScreen : PGStepScreen
@property PGStepSnapshot *fixtureSnapshot;
@property NSUInteger reads;
@end
@implementation PGFixtureScreen
- (PGStepSnapshot *)snapshotInApplication:(XCUIApplication *)application
{
    if([self respondsToSelector:NSSelectorFromString(@"setSnapshotStructure:")] &&
       [self.fixtureSnapshot respondsToSelector:NSSelectorFromString(@"structure")])
        [self setValue:[self.fixtureSnapshot valueForKey:@"structure"] forKey:@"snapshotStructure"];
    [self.eventLog.observationTrace recordSnapshot:self.fixtureSnapshot screen:self reused:self.reads++ > 0 uptime:PGTestUptime];
    return self.fixtureSnapshot;
}
@end
static PGElementNode *Node(NSString *type, NSString *identifier, NSString *label, PGElementRect rect)
{
    PGElementNode *node = [PGElementNode new];
    node.type = type; node.identifier = identifier; node.label = label;
    node.value = @""; node.rect = rect; node.visible = YES; node.interactive = YES; node.clickable = YES;
    node.children = @[];
    return node;
}
static NSArray *Home(void)
{
    return @[Node(@"Button", @"home", @"Home", (PGElementRect){40, 150, 100, 40}), Node(@"Button", @"next", @"Next", (PGElementRect){200, 250, 100, 40})];
}
static NSArray *Form(void)
{
    NSMutableArray *nodes = [NSMutableArray arrayWithObject:Node(@"TextField", @"answer", @"", (PGElementRect){40, 150, 250, 40})];
    for(NSInteger i = 0; i < 4; i++) [nodes addObject:Node(@"Cell", [NSString stringWithFormat:@"key.%ld", (long)i], @[@"A", @"B", @"C", @"D"][i], (PGElementRect){20 + i * 80, 350, 60, 45})];
    return nodes;
}
static NSArray *Preview(void)
{
    return @[Node(@"Image", @"", @"", (PGElementRect){0, 286, 390, 300}),
        Node(@"Button", @"preview.close", @"Close", (PGElementRect){5, 40, 44, 44}),
        Node(@"StaticText", @"", @"3 / 20", (PGElementRect){170, 780, 70, 30}),
        Node(@"Button", @"", @"Share", (PGElementRect){330, 780, 44, 44})];
}
static PGFixtureScreen *Screen(NSArray *nodes, NSString *activity, NSUInteger generation)
{
    PGFixtureScreen *screen = [PGFixtureScreen new]; screen.nodes = nodes; screen.activity = activity;
    screen.observationID = [NSString stringWithFormat:@"host-frame-%lu", (unsigned long)generation];
    screen.captureStartedAt = PGTestUptime; screen.source = @"host_constructed_normalized_tree";
    screen.screenSize = CGSizeMake(390, 844); screen.pixelSize = CGSizeMake(1170, 2532);
    screen.fingerprint = generation + 100; screen.usePoints = YES; screen.hierarchyInspected = YES;
    PGStepSnapshot *snapshot = [PGStepSnapshot new]; snapshot.nodes = nodes; snapshot.pageName = activity; snapshot.elapsedMillis = 4;
    screen.fixtureSnapshot = snapshot;
    return screen;
}
@interface PGFixtureVisualOverlay : PGOverlayGate
@property PGElementNode *fixtureVisualNode;
@property BOOL legacyVisual;
@end
@implementation PGFixtureVisualOverlay
- (PGElementNode *)visualAdCloseForScreen:(PGStepScreen *)screen { return self.fixtureVisualNode; }
- (BOOL)decideVisualAdClose:(PGOverlayDecision *)decision screen:(PGStepScreen *)screen nodes:(NSArray<PGElementNode *> *)nodes
{
    return self.legacyVisual ? NO : [super decideVisualAdClose:decision screen:screen nodes:nodes];
}
@end
static NSArray *Fixture(NSString *family)
{
    NSString *directory = TempDirectory();
    PGTestUptime = 100;
    PGFixtureLog *log = [[PGFixtureLog alloc] initWithDirectory:directory];
    [log enableObservationTrace];
    [log recordEventType:@"task_start" fields:@{@"allows_restart": @YES, @"fixture_provenance": @"host constructed; not a historical device tree"}];
    PGFixtureVisualOverlay *overlay = [PGFixtureVisualOverlay new]; overlay.eventLog = log;
    PGImageGate *image = [PGImageGate new]; image.eventLog = log;
    PGOutsideGate *outside = [PGOutsideGate new]; outside.eventLog = log;
    NSArray *content = Home(); NSString *activity = @"Host.Home"; NSString *gate = @"overlay";
    if([family isEqual:@"paywall"]) content = @[Node(@"Button", @"subscribe", @"Subscribe $9.99", (PGElementRect){40, 650, 300, 50}), Node(@"Button", @"back", @"Back", (PGElementRect){10, 60, 40, 40})];
    if([family isEqual:@"form"]) { content = Form(); activity = @"Host.Form"; }
    BOOL structureFamily = [@[@"structure_frame", @"structure_refresh"] containsObject:family];
    if([family isEqual:@"image"] || [family isEqual:@"pixel_image"] || [family isEqual:@"old_refresh"] || structureFamily)
    { content = Preview(); activity = @"Host.Preview"; gate = @"image"; }
    if([family isEqual:@"picker"])
    { content = @[Node(@"Image", @"PickerOnboardingHeaderViewIcon", @"", (PGElementRect){32, 134, 38, 38}), Node(@"Button", @"", @"好", (PGElementRect){30, 760, 330, 60})]; gate = @"outside"; }
    if([family isEqual:@"ad"])
    { content = @[Node(@"StaticText", @"", @"Advertisement", (PGElementRect){0, 0, 390, 844}), Node(@"Button", @"", @"×", (PGElementRect){5, 40, 40, 40}), Node(@"Button", @"", @"", (PGElementRect){340, 40, 40, 40})]; activity = @"Host.Ad"; }
    BOOL visualFamily = [@[@"ad_visual", @"ad_visual_nil", @"ad_visual_conflict", @"ad_visual_legacy"] containsObject:family];
    if(visualFamily)
    {
        PGElementNode *disabled = Node(@"Button", @"", @"Close Advertisement", (PGElementRect){0, 59, 52, 52});
        disabled.enabled = @NO;
        content = @[Node(@"StaticText", @"", @"Advertisement", (PGElementRect){0, 0, 390, 844}), disabled];
        activity = @"Host.Ad";
        if([family isEqual:@"ad_visual"] || [family isEqual:@"ad_visual_conflict"])
        {
            // A host-supplied normalized glyph, never an OCR/pixel result.
            PGElementNode *visual = Node(@"Button", @"", @"Visual ad close", (PGElementRect){355, 24, 14, 14});
            visual.controller = @""; visual.path = @"";
            visual.visibility = [PGVisibilityEvidence evidenceFromFields:@{@"version": @1, @"basis": @"pixels", @"state": @"unknown"}];
            overlay.fixtureVisualNode = visual;
            if([family isEqual:@"ad_visual_conflict"]) visual.rect = (PGElementRect){20, 70, 14, 14};
        }
        overlay.legacyVisual = [family isEqual:@"ad_visual_legacy"];
    }
    for(NSUInteger step = 1; step <= 5; step++)
    {
        PGTestUptime = [family isEqual:@"ad"] || visualFamily ? 100.125 + step * 4 : 100 + step * 3;
        [overlay beginStep];
        NSUInteger protectedSteps = [family isEqual:@"ad"] || visualFamily ? 4 : 3;
        PGFixtureScreen *screen = Screen(step <= protectedSteps ? content : Home(), step <= protectedSteps ? activity : @"Host.Home", step);
        screen.eventLog = log;
        if([family isEqual:@"pixel_image"] && step <= 3) { screen.usePoints = NO; screen.nodes = @[]; }
        if(structureFamily)
        {
            // Host-constructed raw facts, independent of legacy action nodes.
            Class cls = NSClassFromString(@"PGSnapshotStructure");
            SEL parse = NSSelectorFromString(@"structureFromFields:");
            Require([cls respondsToSelector:parse], @"missing structure value class");
            NSDictionary *fields = TraceRawStructure(screen.observationID);
            id context = ((id (*)(id, SEL, id))[cls methodForSelector:parse])(cls, parse, fields);
            Require(context != nil, @"invalid structure fixture");
            [screen.fixtureSnapshot setValue:context forKey:@"structure"];
            screen.usePoints = NO; // exercise the real Gate's ordered snapshot read too
            if([family isEqual:@"structure_frame"]) [screen setValue:context forKey:@"snapshotStructure"];
            else if(step <= 3) { screen.usePoints = NO; screen.nodes = @[]; }
        }
        if([family isEqual:@"old_refresh"] && step == 2) { screen.observationID = @"host-frame-1"; screen.captureStartedAt = 103; screen.source = @"cache"; screen.fingerprint = 101; }
        [log.observationTrace recordScreen:screen stage:@"post_conversion" uptime:PGTestUptime];
        PGOverlayDecision *decision = [gate isEqual:@"outside"] ? [outside decisionForScreen:screen] :
            ([gate isEqual:@"image"] ? [image decisionForScreen:screen application:nil] : [overlay decisionForScreen:screen application:nil]);
        if(decision.operate)
        {
            // Explicit host simulation of the Player facts, never device execution.
            NSString *executionID = [NSString stringWithFormat:@"host-simulated-%@-%lu", family, (unsigned long)step];
            PGStepScreen *request = [PGStepScreen new]; request.nodes = screen.nodes;
            request.screenSize = screen.screenSize; request.source = @"execution_request";
            NSDictionary *operate = [PGObservationTrace fieldsForOperate:decision.operate];
            [log traceKind:@"execution_input" payload:@{@"execution_id": executionID, @"operate": operate,
                @"frame": [PGObservationTrace frameForScreen:request], @"scene": @"host_simulated",
                @"protected": @NO, @"allows_restart": @YES, @"resolve_element": @NO, @"timeout_ms": @8000}];
            [log traceKind:@"execution_result" payload:@{@"execution_id": executionID, @"result": @0,
                @"result_name": [decision.operate.act caseInsensitiveCompare:@"RESTART"] == NSOrderedSame ? @"intentional" : @"success", @"operate": operate}];
            // Use the very same decision after its simulated execution result.
            [overlay noteDecision:decision succeeded:YES];
        }
        [log traceKind:@"step_end" payload:@{}];
    }
    [log recordEventType:@"task_end" fields:@{}]; [log finish];
    [log.observationTrace finishAt:PGTestUptime];
    NSMutableArray *errors = [NSMutableArray array]; NSArray *records = ReadRecords(log.observationTrace.filePath, errors);
    [[NSFileManager defaultManager] removeItemAtPath:directory error:NULL];
    Require(errors.count == 0, errors.description);
    if(overlay.legacyVisual)
    {
        NSMutableArray *legacy = Clone(records);
        [legacy[0][@"payload"] removeObjectForKey:@"ad_visual_close_version"];
        return legacy;
    }
    return records;
}
static NSDictionary *Record(NSString *kind, NSDictionary *payload, double now, NSUInteger seq)
{
    return @{@"trace_version": @1, @"task_id": @"host-ledger-fixture", @"sequence": @(seq), @"kind": kind, @"uptime": @(now), @"payload": payload};
}
// These are synthetic structural observations, not raw XCUI captures. The
// production gate, codec, trace writer and execution policy produce the tape.
static NSArray *TransitionFixture(NSArray<NSDictionary *> *observations)
{
    NSString *directory = TempDirectory();
    @try {
        PGTestUptime = 100;
        PGFixtureLog *log = [[PGFixtureLog alloc] initWithDirectory:directory];
        [log enableObservationTrace];
        [log recordEventType:@"task_start" fields:@{@"allows_restart": @NO}];
        PGTransitionGate *gate = [[PGTransitionGate alloc] initWithClock:^NSTimeInterval {
            return [log traceUptimeForSite:@"navigation_transition"];
        }];
        gate.eventLog = log;
        PGOutsideGate *outside = [PGOutsideGate new]; outside.eventLog = log;
        PGOverlayGate *overlay = [PGOverlayGate new]; overlay.eventLog = log;
        PGImageGate *image = [PGImageGate new]; image.eventLog = log;
        PGExecutionPolicy *policy = [[PGExecutionPolicy alloc] initWithAllowsRestart:NO];
        NSUInteger index = 0;
        for(NSDictionary *input in observations)
        {
            index++;
            PGTestUptime = [input[@"at"] doubleValue];
            [log traceKind:@"step" payload:@{@"component": @"host_transition_fixture"}];
            [policy beginStep];
            NSUInteger generation = input[@"generation"] ? [input[@"generation"] unsignedIntegerValue] : index;
            BOOL body = [input[@"body"] boolValue];
            PGFixtureScreen *screen = Screen(body ? Home() : @[],
                [NSString stringWithFormat:@"Host.Navigation.Title.%lu", (unsigned long)index], generation);
            screen.eventLog = log;
            if(input[@"source"]) screen.source = input[@"source"];
            screen.outside = [input[@"outside"] boolValue];
            screen.hierarchyUnread = [input[@"unread"] boolValue];
            PGStepSnapshot *snapshot = screen.fixtureSnapshot;
            snapshot.navigationOnly = input[@"nav"] == NSNull.null ? nil : input[@"nav"];
            snapshot.bodyAvailable = snapshot.navigationOnly != nil && body;
            snapshot.sourceObservationID = input[@"source_id"] == NSNull.null || snapshot.navigationOnly == nil ? nil : (input[@"source_id"] ?: screen.observationID);
            snapshot.outside = [input[@"snapshot_outside"] boolValue];
            snapshot.failure = input[@"failure"];
            NSString *known = input[@"known"];
            if(known)
            {
                if([known isEqual:@"capture_outside"])
                {
                    screen.outside = YES; screen.source = @"snapshot-outside";
                    snapshot.outside = YES;
                    snapshot.nodes = @[Node(@"Image", @"PickerOnboardingHeaderViewIcon", @"", (PGElementRect){32,134,38,38}),
                        Node(@"Button", @"Cancel", @"Cancel", (PGElementRect){20,66,36,36})];
                    [log traceKind:@"capture_begin" payload:@{@"observation_id": screen.observationID,
                        @"capture_started_uptime": @(screen.captureStartedAt)}];
                    [log.observationTrace recordSnapshot:snapshot screen:screen reused:NO uptime:PGTestUptime];
                    [log.observationTrace recordScreen:screen stage:@"capture_end" uptime:PGTestUptime];
                    [gate interruptForScene:@"outside"];
                    if(input[@"cover_verdict"])
                        [log traceKind:@"cover_result" payload:@{@"covered": @YES, @"verdict": input[@"cover_verdict"],
                            @"recovery": [input[@"execute_cover"] boolValue] ? @1 : @0}];
                    if([input[@"execute_cover"] boolValue])
                    {
                        PGOperate *dismiss = [outside dismissCoveringScreen:screen.screenSize snapshot:snapshot];
                        [policy authorizeCoverDismissal:dismiss];
                        Require(![policy denialForOperate:dismiss nodes:@[] foreground:YES resolveElement:NO], @"fixture cover permit denied");
                        PGStepScreen *request = [PGStepScreen new]; request.nodes = @[];
                        request.screenSize = screen.screenSize; request.source = @"execution_request";
                        NSDictionary *operate = [PGObservationTrace fieldsForOperate:dismiss];
                        NSString *identifier = [NSString stringWithFormat:@"host-cover-%lu", (unsigned long)index];
                        [log traceKind:@"execution_input" payload:@{@"execution_id": identifier, @"operate": operate,
                            @"frame": [PGObservationTrace frameForScreen:request], @"scene": policy.scene,
                            @"protected": @(policy.protectedScene), @"allows_restart": @(policy.allowsRestart),
                            @"resolve_element": @NO, @"timeout_ms": @8000}];
                        [log traceKind:@"execution_result" payload:@{@"execution_id": identifier, @"result": @0,
                            @"result_name": @"success", @"operate": operate}];
                    }
                }
                else
                {
                    NSString *scene = [known hasPrefix:@"image_"] ? @"image" : ([known hasPrefix:@"overlay_"] ? @"overlay" : known);
                    if([known isEqual:@"image"]) screen.nodes = Preview();
                    else if([known isEqual:@"overlay"]) screen.nodes = @[Node(@"Button", @"subscribe", @"Subscribe $9.99", (PGElementRect){40,650,300,50}), Node(@"Button", @"back", @"Back", (PGElementRect){10,60,40,40})];
                    else if([known isEqual:@"image_slow_hold"])
                    { screen.usePoints = NO; screen.nodes = @[]; snapshot.elapsedMillis = 1601; }
                    else if([known isEqual:@"overlay_absent_hold"]) screen.nodes = Home();
                    else screen.nodes = @[Node(@"Image", @"PickerOnboardingHeaderViewIcon", @"", (PGElementRect){32,134,38,38}), Node(@"Button", @"", @"好", (PGElementRect){30,760,330,60})];
                    snapshot.nodes = screen.nodes;
                    [log.observationTrace recordScreen:screen stage:@"post_conversion" uptime:PGTestUptime];
                    PGOverlayDecision *decision = [scene isEqual:@"image"] ? [image decisionForScreen:screen application:nil] :
                        ([scene isEqual:@"overlay"] ? [overlay decisionForScreen:screen application:nil] : [outside decisionForScreen:screen]);
                    Require(decision.action != PGOverlayActionNone, @"known-scene fixture did not trigger production gate");
                    if([known hasSuffix:@"_hold"])
                        Require(decision.action == PGOverlayActionOperate && decision.outcomeScene == nil, @"hold fixture must have no positive scene evidence");
                    [gate interruptForDecision:decision scene:scene];
                }
                [log traceKind:@"step_end" payload:@{}];
                continue;
            }
            [log.observationTrace recordScreen:screen stage:@"post_conversion" uptime:PGTestUptime];
            PGOverlayDecision *decision = [gate decisionForScreen:screen application:nil];
            [policy observeDecision:decision scene:@"navigation_transition"];
            if(decision.operate)
            {
                Require(![policy denialForOperate:decision.operate nodes:screen.nodes foreground:YES resolveElement:NO], @"fixture production policy denied gate action");
                NSString *identifier = [NSString stringWithFormat:@"host-transition-%lu", (unsigned long)index];
                NSDictionary *operate = [PGObservationTrace fieldsForOperate:decision.operate];
                PGStepScreen *request = [PGStepScreen new]; request.nodes = screen.nodes;
                request.screenSize = screen.screenSize; request.source = @"execution_request";
                // Only command-return facts are simulated. No Player/gesture or
                // application is invoked; all decision fields remain production.
                [log traceKind:@"execution_input" payload:@{@"execution_id": identifier, @"operate": operate,
                    @"frame": [PGObservationTrace frameForScreen:request], @"scene": policy.scene,
                    @"protected": @(policy.protectedScene), @"allows_restart": @(policy.allowsRestart),
                    @"resolve_element": @NO, @"timeout_ms": @8000}];
                [log traceKind:@"execution_result" payload:@{@"execution_id": identifier, @"result": @0,
                    @"result_name": @"success", @"operate": operate}];
            }
            [log traceKind:@"step_end" payload:@{}];
        }
        [log recordEventType:@"task_end" fields:@{}]; [log finish];
        [log.observationTrace finishAt:PGTestUptime];
        NSMutableArray *errors = [NSMutableArray array];
        NSArray *records = ReadRecords(log.observationTrace.filePath, errors);
        Require(errors.count == 0, errors.description);
        return records;
    } @finally { [[NSFileManager defaultManager] removeItemAtPath:directory error:NULL]; }
}
static NSArray *TransitionElapsedObservations(void)
{
    return @[@{@"at": @100, @"nav": @YES}, @{@"at": @102.999, @"nav": @YES},
        @{@"at": @103, @"nav": @YES}, @{@"at": @110, @"nav": @YES},
        @{@"at": @111, @"nav": @NO, @"body": @YES, @"source_id": @"stale-generation"},
        @{@"at": @112, @"nav": @NO, @"body": @NO},
        @{@"at": @113, @"nav": @YES}, @{@"at": @114, @"nav": @NO, @"body": @YES},
        @{@"at": @115, @"nav": @YES}, @{@"at": @118, @"nav": @YES}, @{@"at": @119, @"nav": @YES}];
}
static NSArray *MixedCoverFixture(void)
{
    return TransitionFixture(@[@{@"at": @100, @"nav": @YES},
        @{@"at": @101, @"nav": @NO, @"body": @YES, @"known": @"capture_outside", @"cover_verdict": @1},
        @{@"at": @102, @"nav": @NO, @"body": @YES, @"known": @"capture_outside", @"cover_verdict": @1},
        @{@"at": @103, @"nav": @NO, @"body": @YES, @"known": @"capture_outside", @"cover_verdict": @2, @"execute_cover": @YES},
        @{@"at": @104, @"nav": @YES}, @{@"at": @107, @"nav": @YES}, @{@"at": @108, @"nav": @YES}]);
}
static NSArray *TransitionActions(NSArray *records)
{
    NSMutableArray *actions = [NSMutableArray array];
    for(NSDictionary *r in records) if([r[@"kind"] isEqual:@"gate_result"] && [r[@"payload"][@"gate"] isEqual:@"transition"])
        [actions addObject:r[@"payload"][@"decision"][@"operate"][@"act"] ?: @"NONE"];
    return actions;
}
static NSArray *CoverFixture(void)
{
    NSString *directory = TempDirectory(); PGTestUptime = 200;
    PGFixtureLog *log = [[PGFixtureLog alloc] initWithDirectory:directory]; [log enableObservationTrace];
    PGOutsideGate *outside = [PGOutsideGate new];
    [log traceKind:@"step" payload:@{@"component": @"overlay"}];
    PGFixtureScreen *screen = Screen(@[], @"Peregrine.SystemPhotosPicker", 1);
    screen.source = @"snapshot-outside"; screen.outside = YES;
    screen.fixtureSnapshot.outside = YES;
    screen.fixtureSnapshot.nodes = @[Node(@"Image", @"PickerOnboardingHeaderViewIcon", @"", (PGElementRect){32,134,38,38}),
        Node(@"Button", @"Cancel", @"Cancel", (PGElementRect){20,66,36,36})];
    [log traceKind:@"capture_begin" payload:@{@"observation_id": screen.observationID}];
    [log.observationTrace recordSnapshot:screen.fixtureSnapshot screen:screen reused:NO uptime:PGTestUptime];
    [log.observationTrace recordScreen:screen stage:@"capture_end" uptime:PGTestUptime];
    PGOperate *dismiss = [outside dismissCoveringScreen:screen.screenSize snapshot:screen.fixtureSnapshot];
    PGStepScreen *request = [PGStepScreen new]; request.source = @"execution_request";
    request.nodes = @[]; request.screenSize = screen.screenSize;
    NSDictionary *operate = [PGObservationTrace fieldsForOperate:dismiss];
    [log traceKind:@"execution_input" payload:@{@"execution_id": @"host-cover-return", @"operate": operate,
        @"frame": [PGObservationTrace frameForScreen:request], @"scene": @"outside", @"protected": @YES,
        @"allows_restart": @NO, @"resolve_element": @NO, @"timeout_ms": @8000}];
    [log traceKind:@"execution_result" payload:@{@"execution_id": @"host-cover-return", @"result": @0, @"result_name": @"success", @"operate": operate}];
    [log finish]; [log.observationTrace finishAt:PGTestUptime];
    NSMutableArray *errors = [NSMutableArray array]; NSArray *records = ReadRecords(log.observationTrace.filePath, errors);
    [[NSFileManager defaultManager] removeItemAtPath:directory error:NULL];
    Require(errors.count == 0, errors.description); return records;
}
static NSArray *ShareDismissFixture(BOOL explicitClose)
{
    NSString *directory = TempDirectory(); PGTestUptime = 200;
    PGFixtureLog *log = [[PGFixtureLog alloc] initWithDirectory:directory]; [log enableObservationTrace];
    [log recordEventType:@"task_start" fields:@{@"allows_restart": @YES}];
    [log traceKind:@"step" payload:@{}];
    NSMutableArray *nodes = [@[Node(@"Cell", @"shareCell", @"Share destination", (PGElementRect){20,120,80,80})] mutableCopy];
    if(explicitClose) [nodes addObject:Node(@"Button", @"cancel", @"Cancel", (PGElementRect){20,60,40,40})];
    PGFixtureScreen *screen = Screen(nodes, @"UIActivityContentView", 1); screen.source = @"snapshot";
    [log traceKind:@"capture_begin" payload:@{@"observation_id": screen.observationID, @"capture_started_uptime": @(screen.captureStartedAt)}];
    [log.observationTrace recordScreen:screen stage:@"capture_end" uptime:PGTestUptime];
    PGOutsideGate *outside = [PGOutsideGate new]; outside.eventLog = log;
    PGOverlayDecision *decision = [outside decisionForScreen:screen];
    Require(decision.action == PGOverlayActionOperate && decision.operate && !screen.outside, @"share must be handled by its Gate without a covering capture");
    PGExecutionPolicy *policy = [[PGExecutionPolicy alloc] initWithAllowsRestart:YES];
    [policy observeDecision:decision scene:@"outside"];
    Require(![policy denialForOperate:decision.operate nodes:nodes foreground:YES resolveElement:NO], @"production share permit rejected");
    PGStepScreen *request = [PGStepScreen new]; request.source = @"execution_request"; request.screenSize = screen.screenSize;
    NSDictionary *operate = [PGObservationTrace fieldsForOperate:decision.operate];
    [log traceKind:@"execution_input" payload:@{@"execution_id": @"host-share-dismiss", @"operate": operate,
        @"frame": [PGObservationTrace frameForScreen:request], @"scene": @"outside", @"protected": @YES,
        @"allows_restart": @YES, @"resolve_element": @NO, @"timeout_ms": @8000}];
    [log traceKind:@"execution_result" payload:@{@"execution_id": @"host-share-dismiss", @"result": @0, @"result_name": @"success", @"operate": operate}];
    [log finish]; [log.observationTrace finishAt:PGTestUptime];
    NSMutableArray *errors = [NSMutableArray array]; NSArray *records = ReadRecords(log.observationTrace.filePath, errors);
    [[NSFileManager defaultManager] removeItemAtPath:directory error:NULL];
    Require(errors.count == 0, errors.description); return records;
}
static void AddEvent(NSMutableArray *records, PGRecoveryLedger *ledger, NSDictionary *fields, double now)
{
    NSMutableDictionary *event = [fields mutableCopy]; event[@"uptime"] = @(now);
    [records addObject:Record(@"event", event, now, records.count + 1)];
    for(NSDictionary *derived in [ledger consumeEvent:event uptime:now]) AddEvent(records, ledger, derived, now);
}
static NSArray *LedgerFixture(BOOL refresh)
{
    NSMutableArray *records = [NSMutableArray arrayWithObject:Record(@"trace_header", @{@"trace_version": @1, @"taskID": @"host-ledger-fixture"}, 100, 1)];
    PGRecoveryLedger *ledger = [PGRecoveryLedger new];
    AddEvent(records, ledger, @{@"event_type": @"recovery_observation", @"observation_id": @"old", @"capture_started_uptime": @100, @"key": @"preview", @"scene": @"image_preview", @"fresh": @YES, @"readable": @YES, @"foreground": @YES}, 100);
    AddEvent(records, ledger, @{@"event_type": @"app_restart", @"phase": @"attempt", @"restart_id": @"original-restart-id", @"source": @"image_exit"}, 101);
    AddEvent(records, ledger, @{@"event_type": @"app_restart", @"phase": @"commands_returned", @"restart_id": @"original-restart-id", @"source": @"image_exit"}, 102);
    if(refresh) for(NSUInteger i = 0; i < 2; i++)
        AddEvent(records, ledger, @{@"event_type": @"recovery_observation", @"observation_id": [NSString stringWithFormat:@"fresh-%lu", (unsigned long)i], @"capture_started_uptime": @(103 + i), @"key": @"home", @"scene": @"ordinary", @"fresh": @YES, @"readable": @YES, @"foreground": @YES}, 103 + i);
    else for(NSUInteger i = 0; i < 3; i++)
        AddEvent(records, ledger, @{@"event_type": @"recovery_observation", @"observation_id": @"old", @"capture_started_uptime": @100, @"key": @"home", @"scene": @"ordinary", @"fresh": @YES, @"readable": @YES, @"foreground": @YES}, 103 + i);
    AddEvent(records, ledger, @{@"event_type": @"task_end"}, 110);
    [records addObject:Record(@"trace_end", @{@"complete": @YES}, 110, records.count + 1)];
    return records;
}
static NSMutableArray *EditKind(NSArray *input, NSString *kind, void (^edit)(NSMutableDictionary *))
{
    NSMutableArray *records = Clone(input);
    for(NSMutableDictionary *record in records) if([record[@"kind"] isEqual:kind]) { edit(record); return records; }
    Require(NO, [@"fixture lacks kind:" stringByAppendingString:kind]); return nil;
}
static void Renumber(NSMutableArray *records)
{
    for(NSUInteger i = 0; i < records.count; i++) records[i][@"sequence"] = @(i + 1);
}
static NSMutableArray *RemoveFirstKind(NSArray *input, NSString *kind)
{
    NSMutableArray *records = Clone(input);
    for(NSUInteger i = 0; i < records.count; i++) if([records[i][@"kind"] isEqual:kind]) { [records removeObjectAtIndex:i]; Renumber(records); return records; }
    Require(NO, @"missing mutation target"); return nil;
}
static NSMutableArray *DuplicateFirstKind(NSArray *input, NSString *kind)
{
    NSMutableArray *records = Clone(input);
    for(NSUInteger i = 0; i < records.count; i++) if([records[i][@"kind"] isEqual:kind]) { [records insertObject:Clone(records[i]) atIndex:i]; Renumber(records); return records; }
    Require(NO, @"missing mutation target"); return nil;
}
static NSMutableArray *WithExecutionSnapshot(NSArray *input)
{
    NSMutableArray *records = Clone(input);
    for(NSUInteger i = 0; i < records.count; i++) if([records[i][@"kind"] isEqual:@"execution_input"])
    {
        NSMutableDictionary *record = Clone(records[i]); record[@"kind"] = @"execution_snapshot";
        PGStepSnapshot *snapshot = [PGStepSnapshot new]; snapshot.nodes = Home(); snapshot.outside = YES;
        snapshot.failure = @"host simulated snapshot transport failure"; snapshot.pageName = @"Host.ExecutionSnapshot";
        record[@"payload"] = [@{@"execution_id": records[i][@"payload"][@"execution_id"],
            @"snapshot": [PGObservationTrace fieldsForSnapshot:snapshot]} mutableCopy];
        NSMutableDictionary *phase = Clone(record); phase[@"kind"] = @"event";
        phase[@"payload"] = [@{@"event_type": @"action_phase", @"phase": @"resolve_snapshot",
            @"action": @{@"type": records[i][@"payload"][@"operate"][@"act"]}, @"uptime": record[@"uptime"]} mutableCopy];
        [records insertObject:phase atIndex:i + 1]; [records insertObject:record atIndex:i + 2]; Renumber(records); return records;
    }
    Require(NO, @"no execution for snapshot fixture"); return nil;
}
static void RejectReplay(NSArray *records)
{
    NSDictionary *report = Replay(records, @[]);
    Require(![report[@"passed"] boolValue] && ![report[@"complete"] boolValue], @"corrupt trace was declared complete");
}
static NSArray *InteriorExecutionFixture(void)
{
    NSString *directory=TempDirectory();PGTestUptime=100;
    PGFixtureLog *log=[[PGFixtureLog alloc] initWithDirectory:directory];[log enableObservationTrace];
    [log recordEventType:@"task_start" fields:@{@"allows_restart":@YES}];
    PGStepScreen *screen=Screen(Home(),@"Host.Home",1);
    PGOperate *operate=[PGOperate clickOnNode:Node(@"Button",@"continue",@"Continue",(PGElementRect){10,600,360,48})];
    operate.exactTarget=YES;operate.preparedTapOffset=@[@0.75,@0.5];
    NSDictionary *fields=[PGObservationTrace fieldsForOperate:operate];
    [log traceKind:@"execution_input" payload:@{@"execution_id":@"interior-host",@"operate":fields,
        @"frame":[PGObservationTrace frameForScreen:screen],@"scene":@"ordinary",@"protected":@NO,
        @"allows_restart":@YES,@"resolve_element":@YES,@"timeout_ms":@8000}];
    [log recordEventType:@"interior_point" fields:@{@"execution_id":@"interior-host",@"phase":@"revalidate",
        @"offset":@[@0.75,@0.5],@"point":@[@280,@624],@"actual_receiver_known":@NO}];
    PGStepSnapshot *snapshot=[PGStepSnapshot new];snapshot.nodes=Home();
    [log traceKind:@"execution_snapshot" payload:@{@"execution_id":@"interior-host",@"snapshot":[PGObservationTrace fieldsForSnapshot:snapshot]}];
    [log traceKind:@"execution_result" payload:@{@"execution_id":@"interior-host",@"result":@3,@"result_name":@"skipped",@"operate":fields}];
    [log finish];[log.observationTrace finishAt:PGTestUptime];
    NSMutableArray *errors=[NSMutableArray new];NSArray *records=ReadRecords(log.observationTrace.filePath,errors);
    [[NSFileManager defaultManager] removeItemAtPath:directory error:NULL];Require(errors.count==0,errors.description);return records;
}
static void WriterCheck(void (^body)(PGObservationTrace *), void (^check)(NSArray *, NSUInteger))
{
    NSString *directory = TempDirectory();
    @try {
        PGObservationTrace *trace = [[PGObservationTrace alloc] initWithDirectory:directory taskID:@"host-whitebox"];
        body(trace); [trace finishAt:1000];
        NSMutableArray *errors = [NSMutableArray array]; NSArray *records = ReadRecords(trace.filePath, errors);
        Require(errors.count == 0, errors.description);
        NSUInteger bytes = [[[NSFileManager defaultManager] attributesOfItemAtPath:trace.filePath error:NULL] fileSize];
        check(records, bytes);
    } @finally { [[NSFileManager defaultManager] removeItemAtPath:directory error:NULL]; }
}
static void CheckIncompleteWriter(NSArray *records, NSUInteger bytes)
{
    Require(bytes <= 32 * 1024 * 1024 && records.count <= 20000, @"writer exceeded its file/count budget");
    BOOL gap = NO;
    for(NSDictionary *record in records) if([record[@"kind"] isEqual:@"gap"]) gap = YES;
    Require(gap && [records.lastObject[@"kind"] isEqual:@"trace_end"] && ![records.lastObject[@"payload"][@"complete"] boolValue], @"writer must preserve gap and incomplete footer");
    for(NSDictionary *record in records) Require([NSJSONSerialization dataWithJSONObject:record options:0 error:NULL].length + 1 <= 2 * 1024 * 1024, @"writer exceeded per-record budget");
    RejectReplay(records);
}

#include "structure_reference_scenarios.h"

// Real writer and semantic consumer, with the normal 20k/32MiB limits. The
// filler consists of ignored diagnostic events, not synthetic Gate decisions.
static NSArray *WriteSegmentedFixture(NSString *directory, NSString *splitKind)
{
    NSArray *fixture = Fixture(@"image");
    NSUInteger target = NSNotFound;
    for(NSUInteger i = 1; i + 1 < fixture.count; i++)
        if([fixture[i][@"kind"] isEqual:splitKind]) { target = i; break; }
    Require(target != NSNotFound && target + 1 < 19998, @"missing boundary fixture kind");
    PGObservationTrace *trace = [[PGObservationTrace alloc] initWithDirectory:directory taskID:fixture[0][@"task_id"]];
    for(NSUInteger i = 1; i + 1 < fixture.count; i++)
    {
        if(i == target)
        {
            NSNumber *clock = fixture[i - 1][@"uptime"];
            for(NSUInteger n = 0; n < 19998 - (target + 1); n++) @autoreleasepool {
                [trace recordKind:@"event" payload:@{@"event_type": @"trace_capacity_probe", @"uptime": clock, @"index": @(n)} uptime:clock.doubleValue];
            }
        }
        [trace recordKind:fixture[i][@"kind"] payload:fixture[i][@"payload"] uptime:[fixture[i][@"uptime"] doubleValue]];
        if(i == target && [splitKind isEqual:@"execution_input"])
            [trace recordKind:@"event" payload:@{@"event_type": @"trace_capacity_probe", @"uptime": fixture[i][@"uptime"],
                @"frame": fixture[i][@"payload"][@"frame"]} uptime:[fixture[i][@"uptime"] doubleValue]];
    }
    [trace finishAt:[fixture.lastObject[@"uptime"] doubleValue]];
    NSMutableArray *errors = [NSMutableArray array];
    NSArray *records = ReadRecords(trace.filePath, errors);
    Require(errors.count == 0, errors.description);
    Require(records.count > 20000 && [records[19997][@"kind"] isEqual:splitKind], @"fixture did not cross the real production boundary");
    Require([Replay(records, @[])[@"passed"] boolValue], @"Gate/execution semantic pairing lost across segments");
    return records;
}

static NSMutableDictionary *SegmentManifest(NSString *directory)
{
    NSData *data = [NSData dataWithContentsOfFile:[directory stringByAppendingPathComponent:@"peregrine-observations.manifest.json"]];
    return [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:NULL];
}
static void SaveSegmentManifest(NSString *directory, NSDictionary *manifest)
{
    NSData *data = [NSJSONSerialization dataWithJSONObject:manifest options:0 error:NULL];
    Require([data writeToFile:[directory stringByAppendingPathComponent:@"peregrine-observations.manifest.json"] atomically:YES], @"fixture manifest write failed");
}
// Wire fixtures are independent of the node model's new property. This also
// lets the unchanged pre-fix codec run and reject real versioned input.
static void StripEnabledNodeSchema(id value)
{
    if([value isKindOfClass:NSMutableDictionary.class])
    {
        if(value[@"type"] && value[@"rect"] && value[@"children"])
            [value removeObjectsForKeys:@[@"nodeVersion", @"enabled"]];
        for(id child in [value allValues]) StripEnabledNodeSchema(child);
    }
    else if([value isKindOfClass:NSArray.class])
        for(id child in value) StripEnabledNodeSchema(child);
}
static NSMutableDictionary *EnabledWireFrame(id enabled)
{
    NSMutableDictionary *frame = Clone([PGObservationTrace frameForScreen:Screen(Home(), @"Host.Enabled", 1)]);
    StripEnabledNodeSchema(frame);
    frame[@"nodes"][0][@"nodeVersion"] = @2;
    frame[@"nodes"][0][@"enabled"] = enabled;
    return frame;
}
static id EnabledEvidence(PGElementNode *node)
{
    return [node respondsToSelector:NSSelectorFromString(@"enabled")] ? [node valueForKey:@"enabled"] : nil;
}
#include "visibility_trace_scenarios.h"
#include "tree_integrity_trace_scenarios.h"
#include "node_ownership_trace_scenarios.h"
static NSDictionary *TreeIntegrityTraceWhitebox(void)
{
    NSMutableArray *results = [NSMutableArray array];
    AddTreeIntegrityTraceScenarios(^(NSString *name, void (^body)(void)) {
        @try { body(); [results addObject:@{@"name": name, @"passed": @YES}]; }
        @catch(NSException *exception) { [results addObject:@{@"name": name, @"passed": @NO, @"reason": exception.reason ?: exception.name}]; }
    });
    BOOL passed = YES; for(NSDictionary *r in results) if(![r[@"passed"] boolValue]) passed = NO;
    return @{@"mode": @"tree_integrity_codec", @"passed": @(passed), @"scenarios": results,
        @"fixture_provenance": @"host constructed codec inputs; production codec; no device"};
}
static NSDictionary *VisibilityTraceWhitebox(void)
{
    NSMutableArray *results = [NSMutableArray array];
    AddVisibilityTraceScenarios(^(NSString *name, void (^body)(void)) {
        @try { body(); [results addObject:@{@"name": name, @"passed": @YES}]; }
        @catch(NSException *exception) { [results addObject:@{@"name": name, @"passed": @NO, @"reason": exception.reason ?: exception.name}]; }
    });
    BOOL passed = YES; for(NSDictionary *result in results) if(![result[@"passed"] boolValue]) passed = NO;
    return @{@"mode": @"visibility_codec_whitebox", @"passed": @(passed), @"scenarios": results,
        @"fixture_provenance": @"host constructed codec inputs; production encoder/decoder; no device or network"};
}
static NSDictionary *Whitebox(void)
{
    NSMutableArray *results = [NSMutableArray array]; NSMutableDictionary *fixtures = [NSMutableDictionary dictionary];
    void (^scenario)(NSString *, void (^)(void)) = ^(NSString *name, void (^body)(void)) {
        @try { PGResetTestTransport(); body(); [results addObject:@{@"name": name, @"passed": @YES}]; }
        @catch(NSException *exception) { [results addObject:@{@"name": name, @"passed": @NO, @"reason": exception.reason ?: exception.name}]; }
    };
    AddVisibilityTraceScenarios(scenario);
    AddTreeIntegrityTraceScenarios(scenario);
    AddNodeOwnershipTraceScenarios(scenario);
    scenario(@"enabled_codec_new_unknown_nodes_have_explicit_version_and_null", ^{
        PGElementNode *root = Home()[0]; root.children = @[Home()[1]];
        PGStepScreen *screen = Screen(@[root], @"Host.Enabled", 1); screen.pixelNodes = Home();
        NSDictionary *frame = [PGObservationTrace frameForScreen:screen];
        NSArray *nodes = @[frame[@"nodes"][0], frame[@"nodes"][0][@"children"][0], frame[@"pixelNodes"][0]];
        for(NSDictionary *node in nodes)
        {
            Require([node[@"nodeVersion"] isEqual:@2] && node[@"enabled"] == NSNull.null,
                @"new unknown nodes need version 2 and enabled=null, not an implicit true");
            Require(node.count == 15, @"old strict 13-field decoder must reject new node schema");
        }
    });
    for(id state in @[@YES, @NO, NSNull.null])
        scenario([@"enabled_codec_wire_roundtrip_" stringByAppendingString:[state description]], ^{
            NSDictionary *frame = EnabledWireFrame(state);
            NSError *error = nil; PGStepScreen *decoded = [PGObservationTrace screenFromFrame:frame error:&error];
            Require(decoded != nil && error == nil, @"versioned enabled wire evidence must decode");
            id actual = EnabledEvidence(decoded.nodes[0]);
            Require(state == NSNull.null ? actual == nil : IsBoolean(actual) && [actual isEqual:state], @"enabled tri-state changed");
            Require([[PGObservationTrace frameForScreen:decoded] isEqual:frame], @"enabled wire shape or evidence lost on roundtrip");
            Require(decoded.nodes[0].visible && decoded.nodes[0].interactive && decoded.nodes[0].clickable,
                @"enabled evidence must not rewrite legacy eligibility flags");
        });
    scenario(@"enabled_codec_legacy_nodes_decode_unknown_and_reencode_exactly", ^{
        NSMutableDictionary *legacy = Clone([PGObservationTrace frameForScreen:Screen(Home(), @"Host.Legacy", 7)]);
        StripEnabledNodeSchema(legacy);
        PGStepScreen *decoded = [PGObservationTrace screenFromFrame:legacy error:NULL];
        Require(decoded && EnabledEvidence(decoded.nodes[0]) == nil, @"legacy absence must stay unknown");
        Require([[PGObservationTrace frameForScreen:decoded] isEqual:legacy], @"legacy nodes were silently upgraded");
        [decoded.nodes[0] setValue:@NO forKey:@"enabled"];
        NSDictionary *upgraded = [PGObservationTrace frameForScreen:decoded][@"nodes"][0];
        Require([upgraded[@"nodeVersion"] isEqual:@2] && IsBoolean(upgraded[@"enabled"]) && ![upgraded[@"enabled"] boolValue],
            @"new evidence on a legacy node must not be silently dropped");
    });
    scenario(@"enabled_codec_rejects_partial_fields_numbers_unknown_versions_and_keys", ^{
        NSDictionary *valid = EnabledWireFrame(NSNull.null);
        Require([PGObservationTrace screenFromFrame:valid error:NULL] != nil, @"versioned null fixture must be valid");
        for(NSString *key in @[@"nodeVersion", @"enabled"])
        {
            NSMutableDictionary *bad = Clone(valid); [bad[@"nodes"][0] removeObjectForKey:key];
            Require(![PGObservationTrace screenFromFrame:bad error:NULL], @"partial node evidence accepted as legacy");
        }
        NSDictionary *invalid = @{@"enabled": @[@0, @1, @2, @0.5, @"false", @[], @{}],
            @"nodeVersion": @[@YES, @1, @3, @2.0, @"2", NSNull.null, @[], @{}]};
        for(NSString *key in invalid) for(id value in invalid[key])
        {
            NSMutableDictionary *bad = Clone(valid); bad[@"nodes"][0][key] = value;
            Require(![PGObservationTrace screenFromFrame:bad error:NULL], [@"accepted invalid node evidence:" stringByAppendingString:key]);
        }
        NSMutableDictionary *bad = Clone(valid); bad[@"nodes"][0][@"futureEvidence"] = @YES;
        Require(![PGObservationTrace screenFromFrame:bad error:NULL], @"unknown node key accepted");
    });
    scenario(@"enabled_codec_encoder_rejects_non_boolean_model_evidence", ^{
        PGStepScreen *screen = [PGObservationTrace screenFromFrame:EnabledWireFrame(@YES) error:NULL];
        Require(screen != nil, @"versioned bool fixture must be valid");
        NSNumber *boxedLogical = @(screen.nodes[0].visible && screen.nodes[0].clickable);
        Require(!IsBoolean(boxedLogical), @"C logical boxing must remain numeric test evidence");
        for(id value in @[@0, @1, @0.5, @"true", NSNull.null, boxedLogical])
        {
            [screen.nodes[0] setValue:value forKey:@"enabled"];
            Require([[PGObservationTrace frameForScreen:screen][@"complete"] isEqual:@NO], @"encoder coerced invalid enabled evidence");
        }
    });
    scenario(@"enabled_codec_nested_and_pixel_evidence_preserve_legacy_identity", ^{
        NSMutableDictionary *frame = EnabledWireFrame(@NO);
        NSMutableDictionary *child = Clone(frame[@"nodes"][1]); child[@"nodeVersion"] = @2; child[@"enabled"] = @YES;
        frame[@"nodes"][0][@"children"] = @[child];
        NSMutableDictionary *pixel = Clone(child); pixel[@"enabled"] = NSNull.null; frame[@"pixelNodes"] = @[pixel];
        PGStepScreen *decoded = [PGObservationTrace screenFromFrame:frame error:NULL];
        Require(decoded != nil, @"nested versioned evidence must decode");
        uint64_t hash = [PGElementNode fingerprintOfNodes:decoded.nodes];
        uint64_t indexed = [decoded.nodes[0] structureHashMixingIndex:YES];
        NSString *path = decoded.nodes[0].path;
        [decoded.nodes[0] setValue:@YES forKey:@"enabled"];
        Require(hash == [PGElementNode fingerprintOfNodes:decoded.nodes] && indexed == [decoded.nodes[0] structureHashMixingIndex:YES] &&
            (path == decoded.nodes[0].path || [path isEqual:decoded.nodes[0].path]), @"enabled entered legacy identity");
        [decoded.nodes[0] setValue:@NO forKey:@"enabled"];
        Require([[PGObservationTrace frameForScreen:decoded] isEqual:frame], @"nested/pixel enabled evidence lost");
    });
    scenario(@"enabled_codec_snapshot_legacy_and_structured_outer_shapes_unchanged", ^{
        PGStepScreen *screen = [PGObservationTrace screenFromFrame:EnabledWireFrame(@NO) error:NULL];
        Require(screen != nil, @"versioned bool fixture must be valid");
        for(NSNumber *structured in @[@NO, @YES])
        {
            PGStepSnapshot *snapshot = [PGStepSnapshot new]; snapshot.nodes = screen.nodes;
            if(structured.boolValue) { snapshot.navigationOnly = @NO; snapshot.bodyAvailable = YES; snapshot.sourceObservationID = @"host-enabled"; }
            NSDictionary *fields = [PGObservationTrace fieldsForSnapshot:snapshot];
            Require(fields.count == (structured.boolValue ? 10 : 6), @"enabled changed snapshot outer structure contract");
            PGStepSnapshot *decoded = [PGObservationTrace snapshotFromFields:Clone(fields) error:NULL];
            Require(decoded && [EnabledEvidence(decoded.nodes[0]) isEqual:@NO] && [[PGObservationTrace fieldsForSnapshot:decoded] isEqual:fields],
                @"snapshot enabled evidence did not roundtrip");
            NSMutableDictionary *legacy = Clone(fields); StripEnabledNodeSchema(legacy);
            decoded = [PGObservationTrace snapshotFromFields:legacy error:NULL];
            Require(decoded && EnabledEvidence(decoded.nodes[0]) == nil && [[PGObservationTrace fieldsForSnapshot:decoded] isEqual:legacy],
                @"legacy snapshot nodes gained evidence or changed shape");
        }
    });
    scenario(@"enabled_codec_writer_freezes_evidence_before_mutation", ^{
        PGStepScreen *screen = [PGObservationTrace screenFromFrame:EnabledWireFrame(@NO) error:NULL];
        Require(screen != nil, @"versioned bool fixture must be valid");
        WriterCheck(^(PGObservationTrace *trace) {
            [trace recordScreen:screen stage:@"enabled_frozen" uptime:100];
            [screen.nodes[0] setValue:@YES forKey:@"enabled"];
        }, ^(NSArray *records, NSUInteger bytes) {
            id value = records[1][@"payload"][@"frame"][@"nodes"][0][@"enabled"];
            Require(IsBoolean(value) && ![value boolValue], @"writer retained mutable enabled evidence");
        });
    });
    scenario(@"hierarchy_order_duplicate_ids_hidden_nil_empty_value_rect_roundtrip", ^{
        PGElementNode *root = Node(@"View", @"duplicate", @"", (PGElementRect){-13, 9, 0, 844});
        PGElementNode *hidden = Node(@"Button", @"duplicate", nil, (PGElementRect){123, -5, 77, 0});
        hidden.value = @"private value 中文"; hidden.visible = NO; hidden.interactive = NO; hidden.sheet = YES; hidden.scrollable = YES; hidden.children = nil;
        PGElementNode *empty = Node(@"StaticText", @"duplicate", @"", (PGElementRect){1, 2, 3, 4});
        empty.value = nil; empty.controller = @"Host.Controller"; empty.path = @"0/1"; root.children = @[hidden, empty];
        PGStepScreen *screen = Screen(@[root, empty], @"Host.Tree", 42); screen.fingerprint = UINT64_MAX;
        screen.pixelNodes = @[hidden]; screen.correctionDone = YES;
        NSDictionary *frame = [PGObservationTrace frameForScreen:screen];
        PGStepScreen *decoded = [PGObservationTrace screenFromFrame:Clone(frame) error:NULL];
        Require(decoded && [[PGObservationTrace frameForScreen:decoded] isEqual:frame], @"lossy normalized tree roundtrip");
        Require(decoded.nodes.count == 2 && decoded.nodes[0].children.count == 2 && !decoded.nodes[0].children[0].visible && decoded.fingerprint == UINT64_MAX, @"node shape/order/flags/64bit fingerprint changed");
        Require(decoded.nodes[0].children[0].label == nil && decoded.nodes[0].children[1].value == nil && [decoded.nodes[0].children[1].label isEqual:@""], @"nil collapsed into empty text");
    });
    scenario(@"old_frame_generation_and_timestamp_are_preserved", ^{
        PGStepScreen *screen = Screen(Home(), @"Host.Home", 1); screen.captureStartedAt = 12.125; screen.source = @"cache";
        PGStepScreen *decoded = [PGObservationTrace screenFromFrame:[PGObservationTrace frameForScreen:screen] error:NULL];
        Require([decoded.observationID isEqual:screen.observationID] && decoded.captureStartedAt == 12.125 && [decoded.source isEqual:@"cache"], @"cached frame was freshened");
    });
    scenario(@"snapshot_nil_empty_failure_and_geometry_roundtrip", ^{
        for(id nodes in @[@[], NSNull.null, Home()]) {
            PGStepSnapshot *snapshot = [PGStepSnapshot new]; snapshot.nodes = nodes == NSNull.null ? nil : nodes;
            snapshot.failure = @"host simulated failure"; snapshot.pageName = nil; snapshot.outside = YES; snapshot.elapsedMillis = 1600;
            NSDictionary *fields = [PGObservationTrace fieldsForSnapshot:snapshot];
            PGStepSnapshot *decoded = [PGObservationTrace snapshotFromFields:Clone(fields) error:NULL];
            Require(decoded && [[PGObservationTrace fieldsForSnapshot:decoded] isEqual:fields], @"snapshot fields lost");
        }
    });
    scenario(@"all_required_frame_fields_and_invalid_schema_rejected", ^{
        NSDictionary *frame = [PGObservationTrace frameForScreen:Screen(Home(), @"Host.Home", 1)];
        for(NSString *key in frame) { NSMutableDictionary *bad = [frame mutableCopy]; [bad removeObjectForKey:key]; NSError *error = nil; Require(![PGObservationTrace screenFromFrame:bad error:&error] && error, [@"accepted missing:" stringByAppendingString:key]); }
        for(id bad in @[@[], @1, NSNull.null, @{@"complete": @YES}]) Require(![PGObservationTrace screenFromFrame:bad error:NULL], @"accepted illegal schema");
        for(NSString *key in @[@"complete", @"outside", @"usePoints"]) { NSMutableDictionary *bad = [frame mutableCopy]; bad[key] = @1; Require(![PGObservationTrace screenFromFrame:bad error:NULL], @"accepted numeric bool"); }
        NSMutableDictionary *bad = Clone(frame); bad[@"nodes"][0][@"rect"] = @[@1, @2, @3]; Require(![PGObservationTrace screenFromFrame:bad error:NULL], @"accepted malformed rect");
    });
    scenario(@"all_required_snapshot_fields_rejected_when_missing", ^{
        PGStepSnapshot *snapshot = [PGStepSnapshot new]; snapshot.nodes = Home(); NSDictionary *fields = [PGObservationTrace fieldsForSnapshot:snapshot];
        for(NSString *key in fields) { NSMutableDictionary *bad = [fields mutableCopy]; [bad removeObjectForKey:key]; Require(![PGObservationTrace snapshotFromFields:bad error:NULL], @"accepted incomplete snapshot"); }
    });
    scenario(@"snapshot_structure_nil_false_true_and_body_roundtrip_preserve_shape", ^{
        PGStepSnapshot *snapshot = [PGStepSnapshot new]; snapshot.nodes = @[];
        NSDictionary *legacy = [PGObservationTrace fieldsForSnapshot:snapshot];
        Require(legacy.count == 6 && !legacy[@"navigationOnly"] && !legacy[@"bodyAvailable"], @"nil structure must retain six-field legacy shape");
        PGStepSnapshot *old = [PGObservationTrace snapshotFromFields:Clone(legacy) error:NULL];
        Require(old && old.navigationOnly == nil && old.sourceObservationID == nil && !old.bodyAvailable &&
            [[PGObservationTrace fieldsForSnapshot:old] isEqual:legacy], @"legacy decoding forged structural evidence");
        for(NSNumber *nav in @[@NO, @YES]) for(NSNumber *body in @[@NO, @YES]) for(id source in @[NSNull.null, @"host-structure-1"])
        {
            snapshot.navigationOnly = nav; snapshot.bodyAvailable = body.boolValue;
            snapshot.sourceObservationID = source == NSNull.null ? nil : source;
            NSDictionary *fields = [PGObservationTrace fieldsForSnapshot:snapshot];
            Require(fields.count == 10 && [fields[@"structureVersion"] isEqual:@1] &&
                IsBoolean(fields[@"navigationOnly"]) && [fields[@"navigationOnly"] isEqual:nav] &&
                [fields[@"bodyAvailable"] isEqual:body] && [fields[@"sourceObservationID"] isEqual:source], @"structured encoder lost nullable or boolean evidence");
            PGStepSnapshot *decoded = [PGObservationTrace snapshotFromFields:Clone(fields) error:NULL];
            Require(decoded && decoded.navigationOnly != nil && [decoded.navigationOnly isEqual:nav] &&
                decoded.bodyAvailable == body.boolValue && [[PGObservationTrace fieldsForSnapshot:decoded] isEqual:fields], @"structured roundtrip lost evidence");
        }
    });
    scenario(@"snapshot_structure_rejects_each_missing_key_and_illegal_types", ^{
        PGStepSnapshot *snapshot = [PGStepSnapshot new]; snapshot.nodes = @[];
        snapshot.navigationOnly = @NO; snapshot.bodyAvailable = YES; snapshot.sourceObservationID = @"host-structure-1";
        NSDictionary *fields = [PGObservationTrace fieldsForSnapshot:snapshot];
        Require(fields.count == 10, @"structured snapshot codec not integrated");
        for(NSString *key in fields)
        {
            NSMutableDictionary *bad = Clone(fields); [bad removeObjectForKey:key]; NSError *error = nil;
            Require(![PGObservationTrace snapshotFromFields:bad error:&error] && error, [@"accepted partial structure:" stringByAppendingString:key]);
        }
        NSDictionary *invalid = @{@"structureVersion": @[@YES, @0, @2, @1.5, @"1", NSNull.null, @[]],
            @"navigationOnly": @[@0, @1, @"false", NSNull.null, @[], @{}],
            @"bodyAvailable": @[@0, @1, @"true", NSNull.null, @[], @{}],
            @"sourceObservationID": @[@YES, @42, @[], @{}]};
        for(NSString *key in invalid) for(id value in invalid[key])
        {
            NSMutableDictionary *bad = Clone(fields); bad[key] = value;
            Require(![PGObservationTrace snapshotFromFields:bad error:NULL], [@"accepted invalid structure type:" stringByAppendingString:key]);
        }
        NSMutableDictionary *bad = Clone(fields); bad[@"futureEvidence"] = @YES;
        Require(![PGObservationTrace snapshotFromFields:bad error:NULL], @"accepted unknown structure field");
        snapshot.navigationOnly = @0;
        Require(![[PGObservationTrace fieldsForSnapshot:snapshot][@"complete"] boolValue], @"encoder accepted numeric navigationOnly");
        snapshot.navigationOnly = @NO; snapshot.sourceObservationID = (id)@42;
        Require(![[PGObservationTrace fieldsForSnapshot:snapshot][@"complete"] boolValue], @"encoder accepted non-string generation");
    });
    scenario(@"snapshot_encoder_partial_structure_cannot_masquerade_as_legacy", ^{
        for(NSDictionary *partial in @[@{@"source": @"host-partial"}, @{@"body": @YES}, @{@"source": @"host-partial", @"body": @YES}])
        {
            PGStepSnapshot *snapshot = [PGStepSnapshot new]; snapshot.nodes = @[];
            snapshot.sourceObservationID = partial[@"source"]; snapshot.bodyAvailable = [partial[@"body"] boolValue];
            NSDictionary *fields = [PGObservationTrace fieldsForSnapshot:snapshot];
            Require([fields[@"complete"] isEqual:@NO] && [fields[@"reason"] isEqual:@"partial_snapshot_structure"], @"partial structure silently encoded as legacy");
            Require(![PGObservationTrace snapshotFromFields:fields error:NULL], @"rejected structure decoded as evidence");
        }
    });
    scenario(@"overdeep_and_overcount_trees_rejected_by_encoder_and_decoder", ^{
        PGElementNode *root = Node(@"View", @"root", @"Root", (PGElementRect){0, 0, 390, 844}), *tail = root;
        for(NSUInteger i = 0; i < 70; i++) { PGElementNode *child = Node(@"View", @"nested", @"", (PGElementRect){0, 0, 1, 1}); tail.children = @[child]; tail = child; }
        Require(![[PGObservationTrace frameForScreen:Screen(@[root], @"Host.Deep", 1)][@"complete"] boolValue], @"encoder accepted deep tree");
        PGElementNode *one = Node(@"View", @"many", @"", (PGElementRect){0, 0, 1, 1}); NSMutableArray *many = [NSMutableArray array];
        for(NSUInteger i = 0; i < 5001; i++) [many addObject:one];
        Require(![[PGObservationTrace frameForScreen:Screen(many, @"Host.Many", 1)][@"complete"] boolValue], @"encoder accepted too many nodes");
        NSMutableDictionary *frame = Clone([PGObservationTrace frameForScreen:Screen(@[one], @"Host.Home", 1)]);
        NSMutableDictionary *node = frame[@"nodes"][0]; NSMutableDictionary *last = node;
        for(NSUInteger i = 0; i < 70; i++) { NSMutableDictionary *child = Clone(node); child[@"children"] = @[]; last[@"children"] = @[child]; last = child; }
        Require(![PGObservationTrace screenFromFrame:frame error:NULL], @"decoder accepted deep tree");
        frame = Clone([PGObservationTrace frameForScreen:Screen(@[one], @"Host.Home", 1)]); many = [NSMutableArray array];
        for(NSUInteger i = 0; i < 5001; i++) [many addObject:frame[@"nodes"][0]]; frame[@"nodes"] = many;
        Require(![PGObservationTrace screenFromFrame:frame error:NULL], @"decoder accepted excessive node count");
    });
    scenario(@"codec_and_writer_immediately_freeze_mutable_nodes", ^{
        PGElementNode *node = Node(@"Button", @"before", @"Before", (PGElementRect){1, 2, 3, 4});
        PGStepScreen *screen = Screen(@[node], @"Host.Freeze", 1); NSDictionary *frozen = [PGObservationTrace frameForScreen:screen];
        WriterCheck(^(PGObservationTrace *trace) { [trace recordScreen:screen stage:@"frozen" uptime:100]; node.label = @"After"; node.rect = (PGElementRect){90, 90, 90, 90}; screen.nodes = @[]; }, ^(NSArray *records, NSUInteger bytes) {
            Require([records[1][@"payload"][@"frame"] isEqual:frozen], @"writer retained mutable node references");
            Require([frozen[@"nodes"][0][@"label"] isEqual:@"Before"], @"codec retained mutable node references");
        });
    });
    scenario(@"eventlog_default_has_no_observation_trace_file", ^{
        NSString *directory = TempDirectory();
        @try { PGEventLog *log = [[PGEventLog alloc] initWithDirectory:directory]; [log recordEventType:@"task_start" fields:@{}]; [log finish];
            Require(!log.observationTrace && ![[NSFileManager defaultManager] fileExistsAtPath:[directory stringByAppendingPathComponent:@"peregrine-observations.jsonl"]], @"default logging leaked a semantic trace");
        } @finally { [[NSFileManager defaultManager] removeItemAtPath:directory error:NULL]; }
    });
    for(NSString *family in @[@"paywall", @"image", @"form", @"picker", @"pixel_image", @"ad", @"old_refresh", @"structure_frame", @"structure_refresh"])
        scenario([@"production_gate_trace_roundtrip_" stringByAppendingString:family], ^{
            NSArray *records = Fixture(family); fixtures[family] = records;
            NSDictionary *report = Replay(records, @[]); Require([report[@"passed"] boolValue], report.description);
            Require([report[@"gate_calls_replayed"] integerValue] == 5, @"missing per-call Gate comparisons");
            if([family isEqual:@"pixel_image"]) Require([report[@"snapshot_accesses_recorded"] integerValue] > 0, @"fixture did not exercise snapshot replay");
            if([family isEqual:@"structure_refresh"])
            {
                Require([report[@"snapshot_accesses_recorded"] integerValue] > 0, @"fixture must update structure during the actual gate read");
                BOOL changed = NO;
                for(NSDictionary *record in records)
                    if([record[@"kind"] isEqual:@"gate_result"] && record[@"payload"][@"frame"][@"snapshotStructure"] != nil) changed = YES;
                Require(changed, @"fixture must record the refreshed structure in a gate result");
            }
            if([family isEqual:@"ad"]) { BOOL clock = NO; for(NSDictionary *record in records) if([record[@"kind"] isEqual:@"clock"]) clock = YES; Require(clock, @"fixture did not exercise exact ad clock"); }
        });
    for(NSString *family in @[@"ad_visual", @"ad_visual_nil", @"ad_visual_conflict", @"ad_visual_legacy"])
        scenario([@"writer_to_replayer_" stringByAppendingString:family], ^{
            NSArray *records = Fixture(family); fixtures[family] = records;
            NSDictionary *report = Replay(records, @[]);
            Require([report[@"passed"] boolValue] && [report[@"gate_calls_replayed"] integerValue] == 5, report.description);
            BOOL legacy = [family isEqual:@"ad_visual_legacy"];
            Require(legacy ? records[0][@"payload"][@"ad_visual_close_version"] == nil :
                [records[0][@"payload"][@"ad_visual_close_version"] isEqual:@1], @"writer capability mismatch");
            Require(legacy ? [report[@"ad_visual_inputs_recorded"] integerValue] == 0 :
                [report[@"ad_visual_inputs_recorded"] integerValue] > 0, @"visual hook input not consumed");
            NSUInteger clicks = 0;
            for(NSDictionary *result in report[@"gate_results"])
            {
                NSDictionary *op = result[@"actual"][@"operate"];
                if([op[@"act"] isEqual:@"CLICK"])
                {
                    clicks++;
                    Require([op[@"text"] isEqual:@"Visual ad close"], @"invented non-visual close");
                }
            }
            Require([family isEqual:@"ad_visual"] ? clicks == 2 : clicks == 0, @"nil/legacy/conflicting evidence authorized a click or lost visual retry");
            Require([report[@"not_recomputed"] containsObject:@"OCR"], @"normalized node replay claimed pixel recognition");
        });
    scenario(@"ad_visual_missing_input_under_new_capability_rejected", ^{
        RejectReplay(RemoveFirstKind(fixtures[@"ad_visual"], @"ad_visual"));
        RejectReplay(RemoveFirstKind(fixtures[@"ad_visual_nil"], @"ad_visual"));
    });
    scenario(@"ad_visual_geometry_or_nil_tamper_changes_real_gate_decision", ^{
        RejectReplay(EditKind(fixtures[@"ad_visual"], @"ad_visual", ^(NSMutableDictionary *r) { r[@"payload"][@"node"][@"rect"] = @[@340, @24, @14, @14]; }));
        RejectReplay(EditKind(fixtures[@"ad_visual"], @"ad_visual", ^(NSMutableDictionary *r) { r[@"payload"][@"node"] = NSNull.null; }));
    });
    for(NSString *field in @[@"call_id", @"gate", @"observation_id"])
        scenario([@"ad_visual_wrong_" stringByAppendingString:field], ^{
            RejectReplay(EditKind(fixtures[@"ad_visual"], @"ad_visual", ^(NSMutableDictionary *r) { r[@"payload"][field] = @"wrong"; }));
            RejectReplay(EditKind(fixtures[@"ad_visual_nil"], @"ad_visual", ^(NSMutableDictionary *r) { [r[@"payload"] removeObjectForKey:field]; }));
        });
    scenario(@"ad_visual_strict_payload_node_and_rect_schema", ^{
        for(id invalid in @[@YES, @42, @[], @{}, @{@"rect": @[@355, @24, @14, @14]},
            @{@"rect": @[@355, @24, @14, @14], @"label": @"Install"},
            @{@"rect": @[@355, @24, @14, @14], @"label": @"Visual ad close", @"enabled": @YES}])
            RejectReplay(EditKind(fixtures[@"ad_visual"], @"ad_visual", ^(NSMutableDictionary *r) { r[@"payload"][@"node"] = invalid; }));
        for(id rect in @[@[], @[@355, @24, @14], @[@355, @24, @14, @14, @0],
            @[@YES, @24, @14, @14], @[@355.5, @24, @14, @14], @[@"355", @24, @14, @14],
            @[@1e30, @24, @14, @14], NSNull.null])
            RejectReplay(EditKind(fixtures[@"ad_visual"], @"ad_visual", ^(NSMutableDictionary *r) { r[@"payload"][@"node"][@"rect"] = rect; }));
        RejectReplay(EditKind(fixtures[@"ad_visual"], @"ad_visual", ^(NSMutableDictionary *r) { r[@"payload"][@"extra"] = @1; }));
    });
    scenario(@"ad_visual_duplicate_and_clock_order_rejected", ^{
        RejectReplay(DuplicateFirstKind(fixtures[@"ad_visual"], @"ad_visual"));
        NSMutableArray *records = Clone(fixtures[@"ad_visual"]);
        for(NSUInteger i = 1; i < records.count; i++) if([records[i][@"kind"] isEqual:@"ad_visual"])
        {
            Require([records[i - 1][@"kind"] isEqual:@"clock"], @"missing visual clock mutation target");
            [records exchangeObjectAtIndex:i - 1 withObjectAtIndex:i]; Renumber(records); RejectReplay(records); return;
        }
        Require(NO, @"missing visual input");
    });
    scenario(@"ad_visual_outside_gate_and_capability_downgrade_rejected", ^{
        NSMutableArray *records = Clone(fixtures[@"ad_visual"]); id visual = nil;
        for(NSUInteger i = 0; i < records.count; i++) if([records[i][@"kind"] isEqual:@"ad_visual"])
        { visual = records[i]; [records removeObjectAtIndex:i]; break; }
        Require(visual != nil, @"missing visual mutation target");
        [records insertObject:visual atIndex:1]; Renumber(records); RejectReplay(records);
        RejectReplay(EditKind(fixtures[@"ad_visual"], @"trace_header", ^(NSMutableDictionary *r) { [r[@"payload"] removeObjectForKey:@"ad_visual_close_version"]; }));
        for(id version in @[@YES, @0, @2, @1.5, @"1", NSNull.null])
            RejectReplay(EditKind(fixtures[@"ad_visual"], @"trace_header", ^(NSMutableDictionary *r) { r[@"payload"][@"ad_visual_close_version"] = version; }));
    });
    scenario(@"enabled_codec_entire_legacy_trace_replays_with_exact_post_frames", ^{
        NSMutableArray *records = Clone(fixtures[@"pixel_image"]);
        Require(records.count > 0, @"missing legacy trace source fixture");
        StripEnabledNodeSchema(records);
        fixtures[@"enabled_legacy_nodes"] = records;
        NSDictionary *report = Replay(records, @[]);
        Require([report[@"passed"] boolValue] && [report[@"complete"] boolValue] && [report[@"gate_calls_replayed"] integerValue] == 5,
            @"old trace failed exact gate post-frame replay");
    });
    scenario(@"transition_production_wait_back_hold_until_fresh_body_then_new_budget", ^{
        NSArray *records = TransitionFixture(TransitionElapsedObservations()); fixtures[@"transition_elapsed"] = records;
        Require([TransitionActions(records) isEqual:@[@"WAIT", @"WAIT", @"BACK", @"WAIT", @"WAIT", @"WAIT", @"WAIT", @"NONE", @"WAIT", @"BACK", @"WAIT"]], @"elapsed/title/stale-body/empty-body budget behavior changed");
        NSDictionary *report = Replay(records, @[]);
        Require([report[@"passed"] boolValue], report.description);
        Require([report[@"gate_calls_replayed"] integerValue] == 11 && [report[@"transition_executions_bound"] integerValue] == 10 &&
            [report[@"transition_event_results"] count] > 0 && [report[@"transition_unmatched_outputs"] integerValue] == 0, @"transition decision/output/execution comparisons missing");
        Require(![report[@"fact_only_event_types"] containsObject:@"transition_readiness"] &&
            ![report[@"not_recomputed"] containsObject:@"transition"], @"transition recomputation misreported as facts");
    });
    scenario(@"transition_many_fresh_observations_cannot_shorten_three_seconds", ^{
        NSMutableArray *observations = [NSMutableArray array];
        for(NSUInteger i = 0; i < 10; i++) [observations addObject:@{@"at": @100, @"nav": @YES}];
        [observations addObject:@{@"at": @102.999, @"nav": @YES}];
        [observations addObject:@{@"at": @103, @"nav": @YES}];
        [observations addObject:@{@"at": @104, @"nav": @YES}];
        NSArray *records = TransitionFixture(observations); fixtures[@"transition_fresh_budget"] = records;
        NSArray *actions = TransitionActions(records);
        Require(actions.count == 13 && [actions[11] isEqual:@"BACK"] && [actions[12] isEqual:@"WAIT"], @"three-second BACK or subsequent hold missing");
        for(NSUInteger i = 0; i < 11; i++) Require([actions[i] isEqual:@"WAIT"], @"fresh observations shortened three-second budget");
        NSDictionary *report = Replay(records, @[]); Require([report[@"passed"] boolValue], report.description);
    });
    scenario(@"transition_cached_generation_cannot_spend_fresh_budget", ^{
        NSMutableArray *observations = [NSMutableArray array];
        for(NSUInteger i = 0; i < 10; i++) [observations addObject:@{@"at": @100, @"nav": @YES, @"generation": @1}];
        for(NSUInteger generation = 2; generation <= 8; generation++)
            [observations addObject:@{@"at": @100, @"nav": @YES, @"generation": @(generation)}];
        [observations addObject:@{@"at": @103, @"nav": @YES, @"generation": @9}];
        NSArray *records = TransitionFixture(observations); fixtures[@"transition_cached_budget"] = records;
        NSArray *actions = TransitionActions(records);
        Require(actions.count == 18 && [actions.lastObject isEqual:@"BACK"], @"elapsed budget reset or failed to exhaust");
        for(NSUInteger i = 0; i + 1 < actions.count; i++) Require([actions[i] isEqual:@"WAIT"], @"observation count shortened three-second budget");
        NSDictionary *report = Replay(records, @[]); Require([report[@"passed"] boolValue], report.description);
    });
    scenario(@"transition_legacy_observations_never_forge_false_or_body_release", ^{
        NSArray *records = TransitionFixture(@[@{@"at": @100, @"nav": @YES},
            @{@"at": @104, @"nav": NSNull.null}, @{@"at": @105, @"nav": NSNull.null},
            @{@"at": @106, @"nav": @YES}, @{@"at": @107, @"nav": @NO, @"body": @YES}]);
        fixtures[@"transition_legacy_unknown"] = records;
        Require([TransitionActions(records) isEqual:@[@"WAIT", @"WAIT", @"WAIT", @"BACK", @"NONE"]], @"legacy evidence released hold or spent BACK");
        NSDictionary *report = Replay(records, @[]); Require([report[@"passed"] boolValue], report.description);
    });
    scenario(@"transition_all_legacy_observations_cannot_authorize_back_or_exploration", ^{
        NSArray *records = TransitionFixture(@[@{@"at": @100, @"nav": NSNull.null, @"body": @YES},
            @{@"at": @104, @"nav": NSNull.null, @"body": @YES}, @{@"at": @200, @"nav": NSNull.null, @"body": @YES}]);
        fixtures[@"transition_all_legacy"] = records;
        Require([TransitionActions(records) isEqual:@[@"WAIT", @"WAIT", @"WAIT"]], @"legacy normalized nodes forged structural evidence");
        for(NSDictionary *r in records) if([r[@"kind"] isEqual:@"snapshot"])
            Require([r[@"payload"][@"snapshot"] count] == 6, @"legacy snapshot gained new structural fields");
        NSDictionary *report = Replay(records, @[]); Require([report[@"passed"] boolValue], report.description);
    });
    scenario(@"transition_initial_empty_non_navigation_and_stub_skip_without_clock", ^{
        NSArray *records = TransitionFixture(@[@{@"at": @100, @"nav": @NO},
            @{@"at": @101, @"nav": NSNull.null, @"source": @"stub"}]);
        fixtures[@"transition_initial_clear"] = records;
        Require([TransitionActions(records) isEqual:@[@"NONE", @"NONE"]], @"initial ordinary or stub unexpectedly protected");
        NSUInteger snapshots = 0;
        for(NSDictionary *r in records) { Require(![r[@"kind"] isEqual:@"clock"], @"known body/initial clear/stub read transition clock"); if([r[@"kind"] isEqual:@"snapshot"]) snapshots++; }
        Require(snapshots == 1, @"stub must not acquire a snapshot");
        NSDictionary *report = Replay(records, @[]); Require([report[@"passed"] boolValue], report.description);
    });
    for(NSString *variant in @[@"outside", @"unread", @"snapshot_outside", @"failure", @"unbound", @"missing_source"])
        scenario([@"transition_no_body_release_when_" stringByAppendingString:variant], ^{
            NSMutableDictionary *bad = [@{@"at": @104, @"nav": @NO, @"body": @YES} mutableCopy];
            if([variant isEqual:@"failure"]) bad[@"failure"] = @"host simulated read failure";
            else if([variant isEqual:@"unbound"]) bad[@"source_id"] = @"another-generation";
            else if([variant isEqual:@"missing_source"]) bad[@"source_id"] = NSNull.null;
            else bad[variant] = @YES;
            NSArray *records = TransitionFixture(@[@{@"at": @100, @"nav": @YES}, bad,
                @{@"at": @105, @"nav": @YES}, @{@"at": @106, @"nav": @YES},
                @{@"at": @107, @"nav": @NO, @"body": @YES}]);
            Require([TransitionActions(records) isEqual:@[@"WAIT", @"WAIT", @"BACK", @"WAIT", @"NONE"]], @"invalid body evidence cleared protection");
            NSDictionary *report = Replay(records, @[]); Require([report[@"passed"] boolValue], report.description);
        });
    for(NSString *known in @[@"outside", @"overlay", @"image", @"capture_outside"])
        scenario([@"transition_known_scene_interrupt_resets_old_budget_" stringByAppendingString:known], ^{
            NSArray *records = TransitionFixture(@[@{@"at": @100, @"nav": @YES},
                @{@"at": @101, @"nav": @NO, @"body": @YES, @"known": known},
                @{@"at": @104, @"nav": @YES}, @{@"at": @106.999, @"nav": @YES},
                @{@"at": @107, @"nav": @YES}, @{@"at": @108, @"nav": @YES}]);
            fixtures[[@"transition_interrupt_" stringByAppendingString:known]] = records;
            Require([TransitionActions(records) isEqual:@[@"WAIT", @"WAIT", @"WAIT", @"BACK", @"WAIT"]], @"old budget crossed known-scene phase");
            NSDictionary *report = Replay(records, @[]); Require([report[@"passed"] boolValue], report.description);
            Require([report[@"transition_interrupts_replayed"] integerValue] == 1 &&
                ![report[@"fact_only_component_types"] containsObject:@"transition_interrupt"], @"interrupt was not recomputed");
        });
    scenario(@"transition_interrupt_rearms_back_only_after_new_three_second_budget", ^{
        NSArray *records = TransitionFixture(@[@{@"at": @100, @"nav": @YES}, @{@"at": @103, @"nav": @YES},
            @{@"at": @104, @"nav": @NO, @"body": @YES, @"known": @"image"},
            @{@"at": @105, @"nav": @YES}, @{@"at": @107.999, @"nav": @YES},
            @{@"at": @108, @"nav": @YES}, @{@"at": @109, @"nav": @YES}]);
        fixtures[@"transition_interrupt_rearm"] = records;
        Require([TransitionActions(records) isEqual:@[@"WAIT", @"BACK", @"WAIT", @"WAIT", @"BACK", @"WAIT"]], @"interrupt did not create a separate bounded phase");
        NSDictionary *report = Replay(records, @[]); Require([report[@"passed"] boolValue], report.description);
    });
    for(NSString *hold in @[@"image_slow_hold", @"overlay_absent_hold"])
    {
        scenario([@"transition_unproven_hold_cannot_rearm_spent_back_" stringByAppendingString:hold], ^{
            NSMutableArray *observations = [NSMutableArray array];
            // Overlay's absent hold needs a prior detected paywall. It occurs
            // before unknown protection starts and cannot itself end that hold.
            if([hold hasPrefix:@"overlay"])
                [observations addObject:@{@"at": @99, @"nav": @NO, @"body": @YES, @"known": @"overlay"}];
            [observations addObjectsFromArray:@[@{@"at": @100, @"nav": @YES}, @{@"at": @103, @"nav": @YES},
                @{@"at": @104, @"nav": @YES, @"known": hold}, @{@"at": @105, @"nav": @YES},
                @{@"at": @108, @"nav": @YES}, @{@"at": @109, @"nav": @NO, @"body": @YES}]];
            NSArray *records = TransitionFixture(observations);
            fixtures[[@"transition_unproven_" stringByAppendingString:hold]] = records;
            Require([TransitionActions(records) isEqual:@[@"WAIT", @"BACK", @"WAIT", @"WAIT", @"NONE"]], @"unproven known-gate hold rearmed BACK in the same unknown shell");
            NSDictionary *report = Replay(records, @[]); Require([report[@"passed"] boolValue], report.description);
            Require([report[@"transition_interrupts_replayed"] integerValue] == 0, @"unproven hold interrupted protection");
            for(NSDictionary *r in records) Require(![r[@"kind"] isEqual:@"transition_interrupt"], @"unproven hold wrote an interrupt");
        });
        scenario([@"transition_unproven_hold_cannot_restart_wait_budget_" stringByAppendingString:hold], ^{
            NSMutableArray *observations = [NSMutableArray array];
            if([hold hasPrefix:@"overlay"])
                [observations addObject:@{@"at": @99, @"nav": @NO, @"body": @YES, @"known": @"overlay"}];
            [observations addObjectsFromArray:@[@{@"at": @100, @"nav": @YES},
                @{@"at": @101, @"nav": @YES, @"known": hold}, @{@"at": @103, @"nav": @YES}, @{@"at": @104, @"nav": @YES}]];
            NSArray *records = TransitionFixture(observations);
            Require([TransitionActions(records) isEqual:@[@"WAIT", @"BACK", @"WAIT"]], @"unproven hold restarted three-second timer");
            NSDictionary *report = Replay(records, @[]); Require([report[@"passed"] boolValue], report.description);
            Require([report[@"transition_interrupts_replayed"] integerValue] == 0, @"unproven hold interrupted waiting budget");
        });
        scenario([@"transition_forged_interrupt_after_unproven_hold_rejected_" stringByAppendingString:hold], ^{
            NSMutableArray *bad = Clone(fixtures[[@"transition_unproven_" stringByAppendingString:hold]]);
            BOOL inserted = NO;
            for(NSUInteger i = 0; i < bad.count; i++) if([bad[i][@"kind"] isEqual:@"gate_result"] &&
                bad[i][@"payload"][@"decision"][@"outcomeScene"] == NSNull.null &&
                [@[@"image", @"overlay"] containsObject:bad[i][@"payload"][@"gate"]])
            {
                NSMutableDictionary *control = Clone(bad[i]); control[@"kind"] = @"transition_interrupt";
                control[@"payload"] = [@{@"scene": bad[i][@"payload"][@"gate"]} mutableCopy];
                [bad insertObject:control atIndex:i + 1]; inserted = YES; break;
            }
            Require(inserted, @"fixture missing unproven production hold"); Renumber(bad);
            NSDictionary *report = Replay(bad, @[]);
            Require(![report[@"passed"] boolValue] && [report[@"errors"][0][@"reason"] isEqual:@"transition_interrupt_without_current_known_scene"], report.description);
            Require([report[@"gate_results"] count] > 0 && [[report[@"gate_results"] lastObject][@"passed"] boolValue], @"must reject interrupt after matching production gate output");
        });
    }
    scenario(@"transition_body_release_uses_ordered_clock_and_reports_elapsed_hold", ^{
        NSArray *records = fixtures[@"transition_elapsed"];
        Require(records != nil, @"elapsed fixture missing");
        NSDictionary *body = nil; BOOL clockBeforeBody = NO;
        for(NSUInteger i = 0; i < records.count; i++) if([records[i][@"payload"][@"event_type"] isEqual:@"transition_readiness"] &&
            [records[i][@"payload"][@"phase"] isEqual:@"body_observed"])
        {
            body = records[i][@"payload"];
            clockBeforeBody = i > 0 && [records[i - 1][@"kind"] isEqual:@"clock"] &&
                [records[i - 1][@"payload"][@"site"] isEqual:@"navigation_transition"];
            break;
        }
        Require(body && [body[@"elapsed_ms"] isEqual:@14000] && clockBeforeBody, @"body release lost real observation clock or elapsed hold duration");
        NSDictionary *report = Replay(records, @[]); Require([report[@"passed"] boolValue], report.description);
    });
    scenario(@"mixed_transition_wait_cover_polls_dismiss_then_fresh_transition_budget", ^{
        NSArray *records = MixedCoverFixture(); fixtures[@"mixed_transition_cover_return"] = records;
        Require([TransitionActions(records) isEqual:@[@"WAIT", @"WAIT", @"BACK", @"WAIT"]], @"cover handoff changed production transition budgets");
        NSDictionary *report = Replay(records, @[]);
        Require([report[@"passed"] boolValue], report.description);
        Require([report[@"cover_returns_replayed"] integerValue] == 1 && [report[@"transition_executions_bound"] integerValue] == 4 &&
            [report[@"transition_interrupts_replayed"] integerValue] == 1 && [report[@"execution_results_validated"] integerValue] == 5,
            @"mixed fixture omitted gate/interrupt/cover execution comparisons");
    });
    for(NSString *scene in @[@"ordinary", @"navigation_transition", @"overlay"])
        scenario([@"mixed_cover_request_wrong_scene_rejected_" stringByAppendingString:scene], ^{
            NSMutableArray *bad = Clone(fixtures[@"mixed_transition_cover_return"]); BOOL changed = NO;
            for(NSMutableDictionary *r in bad) if([r[@"kind"] isEqual:@"execution_input"] &&
                [r[@"payload"][@"execution_id"] isEqual:@"host-cover-4"])
            { r[@"payload"][@"scene"] = scene; changed = YES; break; }
            Require(changed, @"mixed fixture lacks cover request");
            NSDictionary *report = Replay(bad, @[]);
            Require(![report[@"passed"] boolValue] && [report[@"errors"][0][@"reason"] isEqual:@"cover_return_scene_mismatch"], report.description);
        });
    scenario(@"mixed_cover_paired_wrong_coordinates_rejected", ^{
        NSMutableArray *bad = Clone(fixtures[@"mixed_transition_cover_return"]); NSUInteger changed = 0;
        for(NSMutableDictionary *r in bad) if([@[@"execution_input", @"execution_result"] containsObject:r[@"kind"]] &&
            [r[@"payload"][@"execution_id"] isEqual:@"host-cover-4"])
        { r[@"payload"][@"operate"][@"pos"] = @[@1, @1, @1, @1]; changed++; }
        Require(changed == 2, @"must change matching cover request/result pair");
        NSDictionary *report = Replay(bad, @[]);
        Require(![report[@"passed"] boolValue] && [report[@"errors"][0][@"reason"] isEqual:@"cover_return_decision_mismatch"], report.description);
    });
    for(NSString *identifier in @[@"host-transition-1", @"host-transition-5"])
        scenario([@"mixed_paired_outside_request_cannot_escape_transition_" stringByAppendingString:identifier], ^{
            NSMutableArray *bad = Clone(fixtures[@"mixed_transition_cover_return"]); NSDictionary *cover = nil; NSUInteger changed = 0;
            for(NSDictionary *r in bad) if([r[@"kind"] isEqual:@"execution_input"] && [r[@"payload"][@"execution_id"] isEqual:@"host-cover-4"])
                cover = Clone(r[@"payload"][@"operate"]);
            Require(cover != nil, @"missing production cover operation");
            for(NSMutableDictionary *r in bad) if([@[@"execution_input", @"execution_result"] containsObject:r[@"kind"]] &&
                [r[@"payload"][@"execution_id"] isEqual:identifier])
            {
                r[@"payload"][@"operate"] = Clone(cover);
                if([r[@"kind"] isEqual:@"execution_input"]) r[@"payload"][@"scene"] = @"outside";
                changed++;
            }
            Require(changed == 2, @"must change request/result together");
            NSDictionary *report = Replay(bad, @[]);
            Require(![report[@"passed"] boolValue] && [report[@"errors"][0][@"reason"] isEqual:@"cover_return_without_current_protected_capture"], report.description);
        });
    for(NSString *variant in @[@"snapshot_source", @"snapshot_observation", @"missing_snapshot", @"missing_capture", @"missing_frame", @"capture_time"])
        scenario([@"mixed_cover_requires_current_capture_and_snapshot_" stringByAppendingString:variant], ^{
            NSMutableArray *bad = Clone(fixtures[@"mixed_transition_cover_return"]); BOOL changed = NO;
            for(NSUInteger i = 0; i < bad.count; i++)
            {
                NSMutableDictionary *r = bad[i], *p = r[@"payload"];
                if([r[@"kind"] isEqual:@"snapshot"] && [p[@"observation_id"] isEqual:@"host-frame-4"])
                {
                    if([variant isEqual:@"snapshot_source"]) { p[@"snapshot"][@"sourceObservationID"] = @"host-frame-3"; changed = YES; }
                    if([variant isEqual:@"snapshot_observation"]) { p[@"observation_id"] = @"host-frame-3"; changed = YES; }
                    if([variant isEqual:@"missing_snapshot"]) { [bad removeObjectAtIndex:i]; changed = YES; }
                }
                if([r[@"kind"] isEqual:@"capture_begin"] && [p[@"observation_id"] isEqual:@"host-frame-4"])
                {
                    if([variant isEqual:@"missing_capture"]) { [bad removeObjectAtIndex:i]; changed = YES; }
                    if([variant isEqual:@"capture_time"]) { p[@"capture_started_uptime"] = @102; changed = YES; }
                }
                if([variant isEqual:@"missing_frame"] && [r[@"kind"] isEqual:@"frame"] && [p[@"stage"] isEqual:@"capture_end"] &&
                    [p[@"frame"][@"observationID"] isEqual:@"host-frame-4"])
                { [bad removeObjectAtIndex:i]; changed = YES; }
                if(changed) break;
            }
            Require(changed, @"mixed fixture lacks current capture mutation target"); Renumber(bad); RejectReplay(bad);
        });
    scenario(@"mixed_cover_same_capture_cannot_execute_second_matching_pair", ^{
        NSMutableArray *bad = Clone(fixtures[@"mixed_transition_cover_return"]); NSMutableDictionary *input = nil; BOOL inserted = NO;
        for(NSUInteger i = 0; i < bad.count; i++) if([bad[i][@"payload"][@"execution_id"] isEqual:@"host-cover-4"])
        {
            if([bad[i][@"kind"] isEqual:@"execution_input"]) input = Clone(bad[i]);
            if([bad[i][@"kind"] isEqual:@"execution_result"])
            {
                NSMutableDictionary *result = Clone(bad[i]);
                input[@"payload"][@"execution_id"] = @"forged-cover-repeat"; result[@"payload"][@"execution_id"] = @"forged-cover-repeat";
                [bad insertObject:input atIndex:i + 1]; [bad insertObject:result atIndex:i + 2]; inserted = YES; break;
            }
        }
        Require(inserted, @"mixed fixture lacks completed cover execution"); Renumber(bad);
        NSDictionary *report = Replay(bad, @[]);
        Require(![report[@"passed"] boolValue] && [report[@"errors"][0][@"reason"] isEqual:@"cover_capture_executed_twice"], report.description);
    });
    scenario(@"mixed_new_transition_paired_back_still_rejected_after_cover_handoff", ^{
        NSMutableArray *bad = Clone(fixtures[@"mixed_transition_cover_return"]); NSUInteger changed = 0;
        for(NSMutableDictionary *r in bad) if([@[@"execution_input", @"execution_result"] containsObject:r[@"kind"]] &&
            [r[@"payload"][@"execution_id"] isEqual:@"host-transition-5"])
        { r[@"payload"][@"operate"][@"act"] = @"BACK"; changed++; }
        Require(changed == 2, @"must change both post-cover WAIT execution facts");
        NSDictionary *report = Replay(bad, @[]);
        Require(![report[@"passed"] boolValue] && [report[@"errors"][0][@"reason"] isEqual:@"transition_execution_does_not_match_recomputed_gate"], report.description);
    });
    scenario(@"transition_forged_interrupt_without_known_scene_rejected", ^{
        NSMutableArray *bad = Clone(fixtures[@"transition_elapsed"]); BOOL inserted = NO;
        for(NSUInteger i = 0; i < bad.count; i++) if([bad[i][@"kind"] isEqual:@"gate_result"])
        {
            NSMutableDictionary *control = Clone(bad[i]); control[@"kind"] = @"transition_interrupt";
            control[@"payload"] = [@{@"scene": @"outside"} mutableCopy];
            [bad insertObject:control atIndex:i + 1]; inserted = YES; break;
        }
        Require(inserted, @"no mutation target"); Renumber(bad);
        NSDictionary *report = Replay(bad, @[]);
        Require(![report[@"passed"] boolValue] && [report[@"errors"][0][@"reason"] isEqual:@"transition_interrupt_without_current_known_scene"], report.description);
    });
    scenario(@"transition_duplicate_and_missing_interrupt_rejected", ^{
        NSArray *base = fixtures[@"transition_interrupt_image"];
        Require(base != nil, @"known-scene fixture missing");
        RejectReplay(RemoveFirstKind(base, @"transition_interrupt"));
        NSDictionary *report = Replay(DuplicateFirstKind(base, @"transition_interrupt"), @[]);
        Require(![report[@"passed"] boolValue] && [report[@"errors"][0][@"reason"] isEqual:@"transition_interrupt_without_active_hold"], report.description);
        RejectReplay(EditKind(base, @"transition_interrupt", ^(NSMutableDictionary *r) { r[@"payload"][@"scene"] = @"overlay"; }));
    });
    scenario(@"transition_paired_known_gate_none_input_result_cannot_authorize_interrupt", ^{
        NSMutableArray *bad = Clone(fixtures[@"transition_interrupt_image"]);
        id nodes = [PGObservationTrace frameForScreen:Screen(Home(), @"Host.Ordinary", 99)][@"nodes"];
        NSUInteger changed = 0;
        for(NSMutableDictionary *r in bad) if([r[@"payload"][@"gate"] isEqual:@"image"] &&
            [@[@"gate_input", @"gate_result"] containsObject:r[@"kind"]])
        {
            r[@"payload"][@"frame"][@"nodes"] = Clone(nodes);
            if([r[@"kind"] isEqual:@"gate_result"])
                r[@"payload"][@"decision"] = Clone([PGObservationTrace fieldsForDecision:[PGOverlayDecision new]]);
            changed++;
        }
        Require(changed == 2, @"paired known-gate input/result mutation not exercised");
        NSDictionary *report = Replay(bad, @[]);
        Require(![report[@"passed"] boolValue] && [report[@"errors"][0][@"reason"] isEqual:@"transition_interrupt_without_current_known_scene"], report.description);
    });
    for(NSString *variant in @[@"unread_only", @"wrong_generation", @"wrong_capture_time", @"missing_capture"])
        scenario([@"transition_capture_interrupt_rejects_" stringByAppendingString:variant], ^{
            NSArray *base = fixtures[@"transition_interrupt_capture_outside"];
            Require(base != nil, @"covered capture fixture missing");
            NSMutableArray *bad = Clone(base);
            if([variant isEqual:@"missing_capture"]) bad = RemoveFirstKind(base, @"capture_begin");
            else for(NSMutableDictionary *r in bad)
            {
                if([variant isEqual:@"unread_only"] && [r[@"kind"] isEqual:@"frame"] && [r[@"payload"][@"stage"] isEqual:@"capture_end"])
                { r[@"payload"][@"frame"][@"outside"] = @NO; r[@"payload"][@"frame"][@"hierarchyUnread"] = @YES; }
                if([r[@"kind"] isEqual:@"capture_begin"])
                {
                    if([variant isEqual:@"wrong_generation"]) r[@"payload"][@"observation_id"] = @"old-capture-generation";
                    if([variant isEqual:@"wrong_capture_time"]) r[@"payload"][@"capture_started_uptime"] = @10;
                }
            }
            NSDictionary *report = Replay(bad, @[]);
            Require(![report[@"passed"] boolValue] && [report[@"errors"][0][@"reason"] isEqual:@"transition_interrupt_without_current_known_scene"], report.description);
        });
    scenario(@"transition_policy_denies_schema_and_ordinary_commands_while_holding", ^{
        PGTransitionGate *gate = [[PGTransitionGate alloc] initWithClock:^NSTimeInterval { return PGTestUptime; }];
        PGExecutionPolicy *policy = [[PGExecutionPolicy alloc] initWithAllowsRestart:NO];
        for(NSUInteger i = 0; i < 2; i++)
        {
            PGTestUptime = 100 + i * 3;
            PGFixtureScreen *screen = Screen(@[], @"Host.Unknown", i + 1);
            screen.fixtureSnapshot.navigationOnly = @YES; screen.fixtureSnapshot.sourceObservationID = screen.observationID;
            PGOverlayDecision *decision = [gate decisionForScreen:screen application:nil];
            Require([decision.operate.act isEqual:i ? @"BACK" : @"WAIT"], @"policy fixture must cover both WAIT and BACK");
            [policy observeDecision:decision scene:@"navigation_transition"];
            Require(![policy denialForOperate:decision.operate nodes:screen.nodes foreground:YES resolveElement:NO], @"gate operation unexpectedly denied");
            for(NSString *act in @[@"SCHEMA", @"CLICK", @"TYPE", @"BACK"])
            {
                PGOperate *ordinary = [PGOperate new]; ordinary.act = act;
                Require([[policy denialForOperate:ordinary nodes:Home() foreground:YES resolveElement:NO] isEqual:@"protected_scene"], [@"ordinary command bypassed hold:" stringByAppendingString:act]);
            }
        }
    });
    scenario(@"transition_clock_missing_extra_wrong_site_and_access_order_rejected", ^{
        NSArray *base = fixtures[@"transition_elapsed"]; Require(base != nil, @"missing transition fixture");
        RejectReplay(RemoveFirstKind(base, @"clock")); RejectReplay(DuplicateFirstKind(base, @"clock"));
        RejectReplay(EditKind(base, @"clock", ^(NSMutableDictionary *r) { r[@"payload"][@"site"] = @"ad_close_wait"; }));
        NSMutableArray *bad = Clone(base);
        for(NSUInteger i = 0; i + 1 < bad.count; i++) if([bad[i][@"kind"] isEqual:@"snapshot"] && [bad[i + 1][@"kind"] isEqual:@"clock"])
        { [bad exchangeObjectAtIndex:i withObjectAtIndex:i + 1]; Renumber(bad); RejectReplay(bad); return; }
        Require(NO, @"fixture did not record ordered snapshot then transition clock");
    });
    scenario(@"transition_readiness_every_field_and_missing_extra_output_rejected", ^{
        NSArray *base = fixtures[@"transition_elapsed"];
        NSMutableArray *missing = Clone(base); BOOL changed = NO;
        for(NSUInteger i = 0; i < missing.count; i++) if([missing[i][@"payload"][@"event_type"] isEqual:@"transition_readiness"])
        { [missing removeObjectAtIndex:i]; changed = YES; break; }
        Require(changed, @"no transition output in fixture"); Renumber(missing); RejectReplay(missing);
        for(NSString *key in @[@"phase", @"reason", @"observation_id", @"elapsed_ms", @"observations", @"budget_ms", @"content_ownership", @"activity_origin", @"recovered"])
        {
            NSMutableArray *bad = Clone(base);
            for(NSMutableDictionary *r in bad) if([r[@"payload"][@"event_type"] isEqual:@"transition_readiness"])
            { r[@"payload"][key] = [key isEqual:@"recovered"] ? @YES : @"tampered"; break; }
            RejectReplay(bad);
        }
        NSMutableArray *extra = Clone(base);
        for(NSUInteger i = 0; i < extra.count; i++) if([extra[i][@"payload"][@"event_type"] isEqual:@"transition_readiness"])
        { [extra insertObject:Clone(extra[i]) atIndex:i]; break; }
        Renumber(extra); RejectReplay(extra);
    });
    for(NSNumber *target in @[@1, @4])
        scenario([NSString stringWithFormat:@"transition_paired_execution_back_%@_cannot_bypass_budget", target], ^{
            NSMutableArray *bad = Clone(fixtures[@"transition_elapsed"]); NSUInteger changed = 0;
            NSString *identifier = [NSString stringWithFormat:@"host-transition-%@", target];
            for(NSMutableDictionary *r in bad) if([@[@"execution_input", @"execution_result"] containsObject:r[@"kind"]] &&
                [r[@"payload"][@"execution_id"] isEqual:identifier]) { r[@"payload"][@"operate"][@"act"] = @"BACK"; changed++; }
            Require(changed == 2, @"must tamper both execution request and result");
            NSDictionary *report = Replay(bad, @[]);
            Require(![report[@"passed"] boolValue] && [report[@"errors"][0][@"reason"] isEqual:@"transition_execution_does_not_match_recomputed_gate"], report.description);
        });
    scenario(@"transition_matching_execution_pair_cannot_execute_one_decision_twice", ^{
        NSMutableArray *bad = Clone(fixtures[@"transition_elapsed"]); NSMutableDictionary *input = nil;
        BOOL inserted = NO;
        for(NSUInteger i = 0; i < bad.count; i++)
        {
            if([bad[i][@"kind"] isEqual:@"execution_input"]) input = Clone(bad[i]);
            if([bad[i][@"kind"] isEqual:@"execution_result"] && [bad[i][@"payload"][@"operate"][@"act"] isEqual:@"BACK"])
            {
                NSMutableDictionary *result = Clone(bad[i]);
                input[@"payload"][@"execution_id"] = @"forged-second-execution";
                result[@"payload"][@"execution_id"] = @"forged-second-execution";
                [bad insertObject:input atIndex:i + 1]; [bad insertObject:result atIndex:i + 2]; inserted = YES; break;
            }
        }
        Require(inserted, @"fixture lacks BACK execution"); Renumber(bad);
        NSDictionary *report = Replay(bad, @[]);
        Require(![report[@"passed"] boolValue] && [report[@"errors"][0][@"reason"] isEqual:@"transition_decision_executed_twice"], report.description);
    });
    scenario(@"transition_paired_source_metadata_and_result_cannot_release_hold", ^{
        NSMutableArray *bad = Clone(fixtures[@"transition_elapsed"]); NSUInteger calls = 0; BOOL changedInput = NO, changedResult = NO;
        for(NSMutableDictionary *r in bad)
        {
            if([r[@"kind"] isEqual:@"gate_input"]) calls++;
            if(calls == 5 && [r[@"kind"] isEqual:@"snapshot"])
            { r[@"payload"][@"snapshot"][@"sourceObservationID"] = NSNull.null; changedInput = YES; }
            if(calls == 5 && [r[@"kind"] isEqual:@"gate_result"])
            { r[@"payload"][@"decision"] = Clone([PGObservationTrace fieldsForDecision:[PGOverlayDecision new]]); changedResult = YES; }
        }
        Require(changedInput && changedResult, @"paired source/result mutation not exercised");
        RejectReplay(bad);
    });
    scenario(@"transition_paired_snapshot_and_frame_generation_still_recomputes_wait", ^{
        NSMutableArray *bad = Clone(fixtures[@"transition_elapsed"]); NSUInteger calls = 0, changed = 0;
        for(NSMutableDictionary *r in bad)
        {
            if([r[@"kind"] isEqual:@"gate_input"]) calls++;
            if(calls == 3 && [@[@"gate_input", @"gate_result"] containsObject:r[@"kind"]])
            { r[@"payload"][@"frame"][@"observationID"] = @"host-frame-2"; changed++; }
            if(calls == 3 && [r[@"kind"] isEqual:@"snapshot"])
            { r[@"payload"][@"observation_id"] = @"host-frame-2"; r[@"payload"][@"snapshot"][@"sourceObservationID"] = @"host-frame-2"; changed++; }
        }
        Require(changed == 3, @"paired frame/source generation mutation not exercised");
        RejectReplay(bad); // duplicated generation cannot authorize the recorded BACK.
    });
    scenario(@"ledger_command_return_is_not_recovery_and_old_frames_cannot_confirm", ^{
        NSArray *records = LedgerFixture(NO); fixtures[@"ledger_old"] = records;
        NSDictionary *report = Replay(records, @[]); Require([report[@"passed"] boolValue], report.description);
        BOOL returned = NO;
        for(NSDictionary *item in report[@"ledger_episode_results"]) { NSDictionary *e = item[@"actual"]; Require(![e[@"result"] isEqual:@"recovered"], @"old generation falsely confirmed recovery"); if([e[@"stage"] isEqual:@"commands_returned"]) returned = [e[@"result"] isEqual:@"unknown"]; }
        Require(returned && [report[@"ledger_episode_results"] count] >= 4, @"Ledger was only compared by count");
    });
    scenario(@"ledger_fresh_observed_return_and_uuid_mapping_match_every_field", ^{
        NSArray *records = LedgerFixture(YES); fixtures[@"ledger_fresh"] = records;
        NSDictionary *report = Replay(records, @[]); Require([report[@"passed"] boolValue], report.description);
        NSDictionary *last = [report[@"ledger_episode_results"] lastObject][@"actual"];
        Require([last[@"result"] isEqual:@"recovered"] && [last[@"restart_id"] isEqual:@"original-restart-id"] && [last[@"reason"] isEqual:@"confirmed_observed_exit"], @"lost recovery result or original restart identity");
    });
    for(NSNumber *explicitClose in @[@NO, @YES])
        scenario([@"share_gate_owned_dismissal_" stringByAppendingString:explicitClose.boolValue ? @"close" : @"swipe"], ^{
            NSString *name = explicitClose.boolValue ? @"share_close" : @"share_swipe";
            NSArray *records = ShareDismissFixture(explicitClose.boolValue); fixtures[name] = records;
            NSDictionary *report = Replay(records, @[]);
            Require([report[@"passed"] boolValue] && [report[@"outside_gate_executions_bound"] integerValue] == 1 &&
                [report[@"cover_returns_replayed"] integerValue] == 0, @"Gate-owned share dismissal was confused with cover return");
        });
    for(NSString *field in @[@"scene", @"protected", @"resolve_element", @"allows_restart", @"paired_back"])
        scenario([@"share_gate_rejects_" stringByAppendingString:field], ^{
            NSMutableArray *records = Clone(ShareDismissFixture(NO));
            for(NSMutableDictionary *row in records)
            {
                NSMutableDictionary *p = row[@"payload"];
                if([field isEqual:@"paired_back"] && [@[@"execution_input", @"execution_result"] containsObject:row[@"kind"]]) p[@"operate"][@"act"] = @"BACK";
                else if([row[@"kind"] isEqual:@"execution_input"])
                {
                    if([field isEqual:@"scene"]) p[field] = @"ordinary";
                    else if(![field isEqual:@"paired_back"]) p[field] = [field isEqual:@"resolve_element"] ? @YES : @NO;
                }
            }
            NSDictionary *report = Replay(records, @[]);
            Require(![report[@"passed"] boolValue] && [report[@"errors"][0][@"reason"] isEqual:@"outside_gate_execution_does_not_match_recomputed_gate"], @"share execution escaped its current Gate permit");
        });
    for(NSString *variant in @[@"capture", @"gate_frame"])
        scenario([@"share_gate_rejects_stale_" stringByAppendingString:variant], ^{
            NSMutableArray *records = Clone(ShareDismissFixture(NO));
            for(NSMutableDictionary *row in records)
            {
                NSMutableDictionary *p = row[@"payload"];
                if([variant isEqual:@"capture"] && [row[@"kind"] isEqual:@"capture_begin"]) p[@"observation_id"] = @"host-prior-capture";
                if([variant isEqual:@"gate_frame"] && [@[@"gate_input", @"gate_result"] containsObject:row[@"kind"]]) p[@"frame"][@"observationID"] = @"host-prior-capture";
            }
            NSDictionary *report = Replay(records, @[]);
            Require(![report[@"passed"] boolValue] && [report[@"errors"][0][@"reason"] isEqual:@"outside_gate_capture_generation_mismatch"], @"share permit survived a mismatched capture generation");
        });
    scenario(@"share_gate_rejects_duplicate_execution", ^{
        NSMutableArray *records = Clone(ShareDismissFixture(NO)); NSMutableArray *extra = [NSMutableArray array];
        for(NSDictionary *row in records)
            if([@[@"execution_input", @"execution_result"] containsObject:row[@"kind"]])
            {
                NSMutableDictionary *copy = Clone(row); copy[@"payload"][@"execution_id"] = @"host-share-second-execution"; [extra addObject:copy];
            }
        [records insertObjects:extra atIndexes:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(records.count - 1, extra.count)]];
        for(NSUInteger i = 0; i < records.count; i++) records[i][@"sequence"] = @(i + 1);
        NSDictionary *report = Replay(records, @[]);
        Require(![report[@"passed"] boolValue] && [report[@"errors"][0][@"reason"] isEqual:@"outside_gate_decision_executed_twice"], @"share decision was executed twice");
    });
    scenario(@"cover_return_replays_production_choice_from_current_snapshot", ^{
        NSArray *records = CoverFixture(); fixtures[@"cover_return"] = records;
        NSDictionary *report = Replay(records, @[]); Require([report[@"passed"] boolValue], report.description);
        Require([report[@"cover_returns_replayed"] integerValue] == 1 && [report[@"gate_calls_replayed"] integerValue] == 0, @"cover return is recomputed separately from three Gate calls");
    });
    scenario(@"cover_return_matching_facts_with_wrong_coordinate_rejected", ^{
        NSMutableArray *records = Clone(CoverFixture());
        for(NSMutableDictionary *r in records) if([@[@"execution_input", @"execution_result"] containsObject:r[@"kind"]]) r[@"payload"][@"operate"][@"pos"] = @[@350,@140,@1,@1];
        RejectReplay(records);
    });
    scenario(@"cover_return_missing_current_snapshot_rejected", ^{
        RejectReplay(RemoveFirstKind(CoverFixture(), @"snapshot"));
    });
    // Adversarial mutations retain the same counts: equality must inspect fields.
    scenario(@"ledger_same_count_wrong_duration_rejected", ^{
        NSMutableArray *records = Clone(LedgerFixture(YES));
        for(NSMutableDictionary *r in records) if([r[@"payload"][@"event_type"] isEqual:@"recovery_episode"] && [r[@"payload"][@"stage"] isEqual:@"finished"]) { r[@"payload"][@"duration_ms"] = @999; break; }
        RejectReplay(records);
    });
    scenario(@"ledger_same_count_wrong_source_rejected", ^{
        NSMutableArray *records = Clone(LedgerFixture(YES));
        for(NSMutableDictionary *r in records) if([r[@"payload"][@"event_type"] isEqual:@"recovery_episode"]) { r[@"payload"][@"source"] = @"tampered"; break; }
        RejectReplay(records);
    });
    scenario(@"ledger_missing_and_extra_derived_events_rejected", ^{
        NSMutableArray *records = Clone(LedgerFixture(YES));
        for(NSUInteger i = 0; i < records.count; i++) if([records[i][@"payload"][@"event_type"] isEqual:@"recovery_episode"]) { [records removeObjectAtIndex:i]; break; }
        for(NSUInteger i = 0; i < records.count; i++) records[i][@"sequence"] = @(i + 1); RejectReplay(records);
    });
    scenario(@"missing_footer_gap_unknown_kind_and_capture_failure_rejected", ^{
        NSArray *base = fixtures[@"image"]; Require(base != nil, @"image fixture unavailable");
        RejectReplay([base subarrayWithRange:NSMakeRange(0, base.count - 1)]);
        for(NSString *kind in @[@"gap", @"future_unknown_kind", @"capture_failure"])
            RejectReplay(EditKind(base, @"frame", ^(NSMutableDictionary *r) { r[@"kind"] = kind; }));
        RejectReplay(EditKind(base, @"trace_end", ^(NSMutableDictionary *r) { r[@"payload"][@"complete"] = @NO; }));
    });
    scenario(@"wrong_version_sequence_incomplete_frame_and_decision_rejected", ^{
        NSArray *base = fixtures[@"image"]; Require(base != nil, @"image fixture unavailable");
        RejectReplay(EditKind(base, @"gate_input", ^(NSMutableDictionary *r) { r[@"trace_version"] = @2; }));
        RejectReplay(EditKind(base, @"gate_input", ^(NSMutableDictionary *r) { r[@"sequence"] = @9999; }));
        RejectReplay(EditKind(base, @"gate_input", ^(NSMutableDictionary *r) { r[@"payload"][@"frame"][@"complete"] = @NO; }));
        RejectReplay(EditKind(base, @"gate_result", ^(NSMutableDictionary *r) { r[@"payload"][@"decision"][@"action"] = @999; }));
        RejectReplay(EditKind(base, @"gate_result", ^(NSMutableDictionary *r) { r[@"payload"][@"outside_after"] = @YES; }));
    });
    scenario(@"mixed_task_trace_rejected", ^{
        NSArray *base = fixtures[@"image"];
        RejectReplay(EditKind(base, @"gate_input", ^(NSMutableDictionary *r) { r[@"task_id"] = @"another-task"; }));
    });
    scenario(@"missing_extra_wrong_call_and_wrong_generation_snapshot_rejected", ^{
        NSArray *base = fixtures[@"pixel_image"]; Require(base != nil, @"snapshot fixture unavailable");
        RejectReplay(EditKind(base, @"snapshot", ^(NSMutableDictionary *r) { r[@"payload"][@"call_id"] = @"wrong"; }));
        RejectReplay(EditKind(base, @"snapshot", ^(NSMutableDictionary *r) { r[@"payload"][@"observation_id"] = @"new-generation"; }));
        NSMutableArray *missing = Clone(base), *extra = Clone(base);
        for(NSUInteger i = 0; i < missing.count; i++) if([missing[i][@"kind"] isEqual:@"snapshot"]) { [missing removeObjectAtIndex:i]; break; }
        for(NSUInteger i = 0; i < extra.count; i++) if([extra[i][@"kind"] isEqual:@"snapshot"]) { [extra insertObject:Clone(extra[i]) atIndex:i]; break; }
        for(NSMutableArray *records in @[missing, extra]) { for(NSUInteger i = 0; i < records.count; i++) records[i][@"sequence"] = @(i + 1); RejectReplay(records); }
    });
    scenario(@"gate_feedback_wrong_call_rejected", ^{
        Require(fixtures[@"form"] != nil, @"form fixture unavailable");
        RejectReplay(EditKind(fixtures[@"form"], @"gate_feedback", ^(NSMutableDictionary *r) { r[@"payload"][@"call_id"] = @"wrong"; }));
    });
    for(NSString *variant in @[@"missing",@"boolean",@"text",@"null",@"before_result",@"after_feedback",@"unsupported_version"])
        scenario([@"gate_feedback_return_clock_" stringByAppendingString:variant], ^{
            NSMutableArray *records=Clone(fixtures[@"form"]); NSNumber *resultTime=nil;
            for(NSMutableDictionary *r in records)
            {
                if([r[@"kind"] isEqual:@"trace_header"]) r[@"payload"][@"paywall_exit_version"]=[variant isEqual:@"unsupported_version"] ? @2 : @1;
                if([r[@"kind"] isEqual:@"execution_result"]) resultTime=r[@"uptime"];
                if([r[@"kind"] isEqual:@"gate_feedback"])
                {
                    r[@"payload"][@"returned_at"]=r[@"uptime"];
                    if([variant isEqual:@"missing"]) [r[@"payload"] removeObjectForKey:@"returned_at"];
                    if([variant isEqual:@"boolean"]) r[@"payload"][@"returned_at"]=@YES;
                    if([variant isEqual:@"text"]) r[@"payload"][@"returned_at"]=@"100";
                    if([variant isEqual:@"null"]) r[@"payload"][@"returned_at"]=NSNull.null;
                    if([variant isEqual:@"before_result"]) r[@"payload"][@"returned_at"]=@([resultTime doubleValue]-.01);
                    if([variant isEqual:@"after_feedback"]) r[@"payload"][@"returned_at"]=@([r[@"uptime"] doubleValue]+.01);
                }
            }
            RejectReplay(records);
        });
    scenario(@"gate_feedback_return_clock_exact_value_accepted", ^{
        NSMutableArray *records=Clone(fixtures[@"form"]);
        for(NSMutableDictionary *r in records)
        {
            if([r[@"kind"] isEqual:@"trace_header"]) r[@"payload"][@"paywall_exit_version"]=@1;
            if([r[@"kind"] isEqual:@"gate_feedback"]) r[@"payload"][@"returned_at"]=r[@"uptime"];
        }
        Require([Replay(records,@[])[@"passed"] boolValue], @"Stored command return time must replay without live clock reads");
    });
    scenario(@"gate_feedback_after_step_cancelled_rejected", ^{
        NSMutableArray *records=Clone(fixtures[@"ad"]); NSUInteger feedbackIndex=NSNotFound;
        for(NSUInteger i=0;i<records.count;i++)
        {
            NSMutableDictionary *r=records[i];
            if([r[@"kind"] isEqual:@"trace_header"]) r[@"payload"][@"paywall_exit_version"]=@1;
            if([r[@"kind"] isEqual:@"gate_feedback"])
            {r[@"payload"][@"returned_at"]=r[@"uptime"];if(feedbackIndex==NSNotFound)feedbackIndex=i;}
        }
        Require(feedbackIndex!=NSNotFound,@"Fixture must contain a real command feedback");
        NSMutableDictionary *feedback=records[feedbackIndex];[records removeObjectAtIndex:feedbackIndex];
        for(NSUInteger i=feedbackIndex;i<records.count;i++) if([records[i][@"kind"] isEqual:@"step"])
        {feedback[@"uptime"]=records[i][@"uptime"];[records insertObject:feedback atIndex:i+1];break;}
        Renumber(records);NSDictionary *report=Replay(records,@[]);
        Require(![report[@"passed"] boolValue] && [report[@"errors"][0][@"reason"] isEqual:@"cancelled_gate_feedback"],
            [NSString stringWithFormat:@"A historical matching call/result cannot restore feedback eligibility after a new step: %@",report[@"errors"]]);
    });
    // Review regressions: each mutation must fail semantically, with intact sequence/footer.
    for(NSString *kind in @[@"execution_input", @"execution_result"])
        for(NSString *variant in @[@"missing", @"empty", @"wrong_type"])
            scenario([NSString stringWithFormat:@"execution_%@_%@_id_rejected", kind, variant], ^{
                RejectReplay(EditKind(fixtures[@"image"], kind, ^(NSMutableDictionary *r) {
                    if([variant isEqual:@"missing"]) [r[@"payload"] removeObjectForKey:@"execution_id"];
                    else r[@"payload"][@"execution_id"] = [variant isEqual:@"empty"] ? @"" : @42;
                }));
            });
    for(NSString *kind in @[@"execution_input", @"execution_result"])
        scenario([kind stringByAppendingString:@"_duplicate_rejected"], ^{ RejectReplay(DuplicateFirstKind(fixtures[@"image"], kind)); });
    scenario(@"execution_result_without_request_rejected", ^{ RejectReplay(RemoveFirstKind(fixtures[@"image"], @"execution_input")); });
    scenario(@"execution_missing_result_at_footer_rejected", ^{
        NSMutableArray *records = Clone(fixtures[@"image"]);
        for(NSInteger i = records.count - 1; i >= 0; i--) {
            if([records[i][@"kind"] isEqual:@"gate_feedback"]) [records removeObjectAtIndex:i];
            else if([records[i][@"kind"] isEqual:@"execution_result"]) { [records removeObjectAtIndex:i]; break; }
        }
        Renumber(records);
        NSDictionary *report = Replay(records, @[]);
        Require(![report[@"passed"] boolValue] && [report[@"errors"][0][@"reason"] isEqual:@"missing_execution_result_at_footer"], @"missing result must be rejected at footer");
    });
    for(id result in @[@"success", @YES, @(-1), @4, @0.5])
        scenario([NSString stringWithFormat:@"execution_illegal_result_%@_%@_rejected", [result class], result], ^{
            RejectReplay(EditKind(fixtures[@"image"], @"execution_result", ^(NSMutableDictionary *r) { r[@"payload"][@"result"] = result; }));
        });
    scenario(@"execution_result_name_disagrees_rejected", ^{
        RejectReplay(EditKind(fixtures[@"image"], @"execution_result", ^(NSMutableDictionary *r) { r[@"payload"][@"result_name"] = @"skipped"; }));
    });
    for(NSString *kind in @[@"execution_input", @"execution_result"])
        scenario([kind stringByAppendingString:@"_incomplete_operate_rejected"], ^{
            RejectReplay(EditKind(fixtures[@"image"], kind, ^(NSMutableDictionary *r) { [r[@"payload"][@"operate"] removeObjectForKey:@"queryText"]; }));
        });
    scenario(@"execution_result_changed_operate_rejected", ^{
        RejectReplay(EditKind(fixtures[@"image"], @"execution_result", ^(NSMutableDictionary *r) { r[@"payload"][@"operate"][@"text"] = @"tampered"; }));
    });
    scenario(@"gate_feedback_before_execution_rejected", ^{
        NSMutableArray *records = Clone(fixtures[@"form"]); NSUInteger feedback = NSNotFound, input = NSNotFound;
        for(NSUInteger i = 0; i < records.count; i++) {
            if(input == NSNotFound && [records[i][@"kind"] isEqual:@"execution_input"]) input = i;
            if([records[i][@"kind"] isEqual:@"gate_feedback"]) { feedback = i; break; }
        }
        id row = records[feedback]; [records removeObjectAtIndex:feedback]; [records insertObject:row atIndex:input]; Renumber(records); RejectReplay(records);
    });
    scenario(@"gate_feedback_success_requires_success_result_rejected", ^{
        RejectReplay(EditKind(fixtures[@"form"], @"execution_result", ^(NSMutableDictionary *r) { r[@"payload"][@"result"] = @2; r[@"payload"][@"result_name"] = @"execution_failed"; }));
    });
    scenario(@"gate_feedback_different_original_operate_rejected", ^{
        NSMutableArray *records = Clone(fixtures[@"form"]); NSString *executionID = nil;
        for(NSMutableDictionary *r in records) {
            if(!executionID && [r[@"kind"] isEqual:@"execution_input"]) executionID = r[@"payload"][@"execution_id"];
            if(executionID && [r[@"payload"][@"execution_id"] isEqual:executionID]) r[@"payload"][@"operate"][@"text"] = @"unrelated execution";
        }
        RejectReplay(records);
    });
    scenario(@"snapshot_reuse_cannot_cross_observation_generation_rejected", ^{
        NSMutableArray *records = Clone(fixtures[@"pixel_image"]); NSDictionary *first = nil; BOOL changed = NO;
        for(NSMutableDictionary *r in records) if([r[@"kind"] isEqual:@"snapshot"]) {
            if(!first) first = Clone(r[@"payload"]);
            else if(![r[@"payload"][@"observation_id"] isEqual:first[@"observation_id"]]) {
                r[@"payload"][@"snapshot_id"] = first[@"snapshot_id"]; r[@"payload"][@"reused"] = @YES;
                Require([r[@"payload"][@"snapshot"] isEqual:first[@"snapshot"]], @"cross-generation fixture must keep identical snapshot fields"); changed = YES; break;
            }
        }
        Require(changed, @"no later snapshot generation"); RejectReplay(records);
    });
    scenario(@"form_recovered_tampering_rejected", ^{
        NSMutableArray *records = Clone(fixtures[@"form"]); BOOL changed = NO;
        for(NSMutableDictionary *r in records) if([r[@"payload"][@"event_type"] isEqual:@"form_recovery"] && r[@"payload"][@"recovered"]) {
            r[@"payload"][@"recovered"] = @((BOOL)![r[@"payload"][@"recovered"] boolValue]); changed = YES; break;
        }
        Require(changed, @"fixture must produce a recovery state"); RejectReplay(records);
    });
    for(NSString *variant in @[@"missing", @"extra", @"unknown_phase", @"changed_stage"])
        scenario([@"form_output_" stringByAppendingString:variant], ^{
            NSMutableArray *records = Clone(fixtures[@"form"]); BOOL changed = NO;
            for(NSUInteger i = 0; i < records.count; i++) {
                NSMutableDictionary *r = records[i]; if(![r[@"payload"][@"event_type"] isEqual:@"form_recovery"]) continue;
                if([variant isEqual:@"missing"]) [records removeObjectAtIndex:i];
                else if([variant isEqual:@"extra"]) [records insertObject:Clone(r) atIndex:i];
                else if([variant isEqual:@"unknown_phase"]) r[@"payload"][@"phase"] = @"future_unknown_form_output";
                else { if(!r[@"payload"][@"stage"]) continue; r[@"payload"][@"stage"] = @"tampered_stage"; }
                changed = YES; break;
            }
            Require(changed, @"missing form mutation target"); Renumber(records); RejectReplay(records);
        });
    scenario(@"execution_snapshot_outside_failure_original_nodes_are_valid_facts", ^{
        NSArray *records = WithExecutionSnapshot(fixtures[@"image"]); fixtures[@"execution_snapshot"] = records;
        NSDictionary *report = Replay(records, @[]);
        Require([report[@"passed"] boolValue] && [report[@"execution_snapshots_validated"] integerValue] == 1, report.description);
    });
    scenario(@"execution_snapshot_structured_metadata_validated_without_extra_device_reads", ^{
        NSMutableArray *records = WithExecutionSnapshot(fixtures[@"image"]);
        for(NSMutableDictionary *r in records) if([r[@"kind"] isEqual:@"execution_snapshot"])
        {
            PGStepSnapshot *snapshot = [PGObservationTrace snapshotFromFields:r[@"payload"][@"snapshot"] error:NULL];
            snapshot.navigationOnly = @NO; snapshot.bodyAvailable = YES; snapshot.sourceObservationID = @"host-execution-snapshot";
            r[@"payload"][@"snapshot"] = Clone([PGObservationTrace fieldsForSnapshot:snapshot]);
            Require([r[@"payload"][@"snapshot"] count] == 10, @"structured execution snapshot not encoded");
        }
        fixtures[@"execution_snapshot_structured"] = records;
        NSDictionary *report = Replay(records, @[]);
        Require([report[@"passed"] boolValue] && [report[@"execution_snapshots_validated"] integerValue] == 1 &&
            [report[@"execution_snapshot_read_phases"] integerValue] == 1, report.description);
        for(NSString *key in @[@"structureVersion", @"navigationOnly", @"sourceObservationID", @"bodyAvailable"])
            RejectReplay(EditKind(records, @"execution_snapshot", ^(NSMutableDictionary *r) { [r[@"payload"][@"snapshot"] removeObjectForKey:key]; }));
    });
    for(NSString *variant in @[@"missing_id", @"empty_id", @"orphan_id", @"missing_snapshot", @"extra_payload", @"incomplete", @"bad_outside", @"bad_failure", @"bad_nodes"])
        scenario([@"execution_snapshot_rejects_" stringByAppendingString:variant], ^{
            RejectReplay(EditKind(WithExecutionSnapshot(fixtures[@"image"]), @"execution_snapshot", ^(NSMutableDictionary *r) {
                NSMutableDictionary *p = r[@"payload"];
                if([variant isEqual:@"missing_id"]) [p removeObjectForKey:@"execution_id"];
                else if([variant isEqual:@"empty_id"]) p[@"execution_id"] = @"";
                else if([variant isEqual:@"orphan_id"]) p[@"execution_id"] = @"no-such-execution";
                else if([variant isEqual:@"missing_snapshot"]) [p removeObjectForKey:@"snapshot"];
                else if([variant isEqual:@"extra_payload"]) p[@"unmodeled"] = @YES;
                else if([variant isEqual:@"incomplete"]) p[@"snapshot"][@"complete"] = @NO;
                else if([variant isEqual:@"bad_outside"]) p[@"snapshot"][@"outside"] = @1;
                else if([variant isEqual:@"bad_failure"]) p[@"snapshot"][@"failure"] = @42;
                else p[@"snapshot"][@"nodes"] = @{@"invalid": @YES};
            }));
        });
    scenario(@"execution_snapshot_duplicate_and_late_rejected", ^{
        NSArray *base = WithExecutionSnapshot(fixtures[@"image"]);
        RejectReplay(DuplicateFirstKind(base, @"execution_snapshot"));
        NSMutableArray *records = Clone(base);
        for(NSUInteger i = 0; i + 1 < records.count; i++) if([records[i][@"kind"] isEqual:@"execution_snapshot"]) {
            [records exchangeObjectAtIndex:i withObjectAtIndex:i + 1]; break;
        }
        Renumber(records); RejectReplay(records);
    });
    scenario(@"execution_snapshot_every_required_field_missing_rejected", ^{
        for(NSString *field in @[@"complete", @"nodes", @"pageName", @"outside", @"failure", @"elapsedMillis"])
            RejectReplay(EditKind(WithExecutionSnapshot(fixtures[@"image"]), @"execution_snapshot", ^(NSMutableDictionary *r) { [r[@"payload"][@"snapshot"] removeObjectForKey:field]; }));
    });
    scenario(@"execution_all_result_enums_are_facts_with_consistent_feedback", ^{
        NSArray *names = @[@"success", @"target_not_found", @"execution_failed", @"skipped"];
        for(NSUInteger result = 0; result < names.count; result++) {
            NSMutableArray *records = Clone(fixtures[@"image"]);
            for(NSMutableDictionary *r in records) {
                if([r[@"kind"] isEqual:@"execution_result"]) { r[@"payload"][@"result"] = @(result); r[@"payload"][@"result_name"] = result == 0 && [r[@"payload"][@"operate"][@"act"] caseInsensitiveCompare:@"RESTART"] == NSOrderedSame ? @"intentional" : names[result]; }
                if([r[@"kind"] isEqual:@"gate_feedback"]) r[@"payload"][@"succeeded"] = @((BOOL)(result == 0));
            }
            NSDictionary *report = Replay(records, @[]); Require([report[@"passed"] boolValue], report.description);
        }
    });
    scenario(@"execution_complete_operate_schema_rejects_each_missing_field_and_bad_geometry", ^{
        NSDictionary *operate = nil;
        for(NSDictionary *r in fixtures[@"image"]) if([r[@"kind"] isEqual:@"execution_input"]) { operate = r[@"payload"][@"operate"]; break; }
        for(NSString *kind in @[@"execution_input", @"execution_result"]) {
            for(NSString *field in operate)
                RejectReplay(EditKind(fixtures[@"image"], kind, ^(NSMutableDictionary *r) { [r[@"payload"][@"operate"] removeObjectForKey:field]; }));
            for(id bad in @[@[@0, @0, @1], @[@0, @0, @YES, @1], @[@0, @0, @1.5, @1]])
                RejectReplay(EditKind(fixtures[@"image"], kind, ^(NSMutableDictionary *r) { r[@"payload"][@"operate"][@"pos"] = bad; }));
            RejectReplay(EditKind(fixtures[@"image"], kind, ^(NSMutableDictionary *r) { r[@"payload"][@"operate"][@"path"] = @[@{@"x": @0, @"y": @"bad"}]; }));
        }
    });
    scenario(@"execution_swipe_screen_bounds_normalization_is_exact", ^{
        NSMutableArray *records = Clone(fixtures[@"image"]); NSString *identifier = nil;
        for(NSMutableDictionary *r in records) {
            if(!identifier && [r[@"kind"] isEqual:@"execution_input"]) identifier = r[@"payload"][@"execution_id"];
            if(identifier && [r[@"payload"][@"execution_id"] isEqual:identifier]) {
                r[@"payload"][@"operate"][@"act"] = @"SWIPE_UP";
                r[@"payload"][@"operate"][@"pos"] = [r[@"kind"] isEqual:@"execution_input"] ? @[@0, @0, @0, @0] : @[@0, @0, @390, @844];
            }
            // This host execution is independent of the earlier Gate decision.
        }
        for(NSDictionary *r in records) if([r[@"kind"] isEqual:@"gate_feedback"]) {records=RemoveFirstKind(records,@"gate_feedback");break;}
        Require([Replay(records, @[])[@"passed"] boolValue], @"legitimate Player swipe bounds expansion rejected");
        RejectReplay(EditKind(records, @"execution_result", ^(NSMutableDictionary *r) { r[@"payload"][@"operate"][@"pos"] = @[@1, @0, @390, @844]; }));
    });
    scenario(@"form_output_order_and_last_missing_event_rejected", ^{
        NSMutableArray *records = Clone(fixtures[@"form"]); NSMutableArray *indices = [NSMutableArray array];
        for(NSUInteger i = 0; i < records.count; i++) if([records[i][@"payload"][@"event_type"] isEqual:@"form_recovery"]) [indices addObject:@(i)];
        Require(indices.count > 1, @"form outputs absent");
        [records exchangeObjectAtIndex:[indices[0] unsignedIntegerValue] withObjectAtIndex:[indices[1] unsignedIntegerValue]];
        Renumber(records); RejectReplay(records);
        records = Clone(fixtures[@"form"]); [records removeObjectAtIndex:[indices.lastObject unsignedIntegerValue]];
        Renumber(records); RejectReplay(records);
    });
    scenario(@"execution_snapshot_read_phase_requires_snapshot_before_result", ^{
        RejectReplay(RemoveFirstKind(WithExecutionSnapshot(fixtures[@"image"]), @"execution_snapshot"));
    });
    scenario(@"execution_snapshot_requires_preceding_read_phase", ^{
        NSMutableArray *records = WithExecutionSnapshot(fixtures[@"image"]);
        for(NSUInteger i = 0; i < records.count; i++) if([records[i][@"payload"][@"phase"] isEqual:@"resolve_snapshot"]) { [records removeObjectAtIndex:i]; break; }
        Renumber(records); RejectReplay(records);
    });
    scenario(@"interior_execution_revalidation_is_an_explicit_snapshot_read", ^{
        NSDictionary *report=Replay(InteriorExecutionFixture(),@[]);
        Require([report[@"passed"] boolValue] && [report[@"execution_snapshots_validated"] integerValue]==1,
            @"A real interior revalidate event authorizes one recorded snapshot fact, not an input or successful outcome");
    });
    for(NSString *mode in @[@"wrong_execution",@"wrong_offset",@"protected",@"missing_hint",@"missing_snapshot"])
        scenario([@"interior_snapshot_rejects_" stringByAppendingString:mode], ^{
            NSMutableArray *records=Clone(InteriorExecutionFixture());
            if([mode isEqual:@"missing_snapshot"]) {RejectReplay(RemoveFirstKind(records,@"execution_snapshot"));return;}
            for(NSMutableDictionary *row in records)
            {
                NSMutableDictionary *p=row[@"payload"];
                if([p[@"event_type"] isEqual:@"interior_point"])
                {
                    if([mode isEqual:@"wrong_execution"]) p[@"execution_id"]=@"other";
                    if([mode isEqual:@"wrong_offset"]) p[@"offset"]=@[@0.25,@0.5];
                }
                if([row[@"kind"] isEqual:@"execution_input"])
                {
                    if([mode isEqual:@"protected"]) p[@"protected"]=@YES;
                    if([mode isEqual:@"missing_hint"]) [p[@"operate"] removeObjectForKey:@"preparedTapOffset"];
                }
            }
            RejectReplay(records);
        });
    scenario(@"execution_success_names_follow_actual_act_and_enum", ^{
        for(NSString *act in @[@"CLICK", @"RESTART", @"restart"])
            for(NSString *name in @[@"success", @"app_not_foreground", @"intentional", @"intentional_not_foreground"])
                for(NSNumber *value in @[@0, @1, @2, @3]) {
                    NSMutableArray *records = Clone(fixtures[@"image"]); NSString *identifier = nil;
                    for(NSMutableDictionary *r in records) {
                        if(!identifier && [r[@"kind"] isEqual:@"execution_input"]) identifier = r[@"payload"][@"execution_id"];
                        if(identifier && [r[@"payload"][@"execution_id"] isEqual:identifier]) {
                            r[@"payload"][@"operate"][@"act"] = act;
                            if([r[@"kind"] isEqual:@"execution_result"]) { r[@"payload"][@"result"] = value; r[@"payload"][@"result_name"] = name; }
                        }
                    }
                    for(NSDictionary *r in records) if([r[@"kind"] isEqual:@"gate_feedback"]) {records=RemoveFirstKind(records,@"gate_feedback");break;}
                    BOOL restart = [act caseInsensitiveCompare:@"RESTART"] == NSOrderedSame;
                    BOOL valid = value.integerValue == 0 && [(restart ? @[@"intentional", @"intentional_not_foreground"] : @[@"success", @"app_not_foreground"]) containsObject:name];
                    NSDictionary *report = Replay(records, @[]);
                    Require([report[@"passed"] boolValue] == valid, [NSString stringWithFormat:@"invalid result-name combination: %@ %@ %@", act, value, name]);
                }
    });
    scenario(@"writer_repeated_large_observations_preserve_every_record_with_fixed_budget", ^{
        NSString *text = [@"x" stringByPaddingToLength:32700 withString:@"x" startingAtIndex:0];
        NSMutableArray *nodes = [NSMutableArray array];
        for(NSUInteger i = 0; i < 30; i++)
            [nodes addObject:Node(@"Button", [NSString stringWithFormat:@"large.%lu", (unsigned long)i], text,
                (PGElementRect){10, 20, 30, 40})];
        PGStepScreen *screen = Screen(nodes, @"Host.Capacity", 1);
        NSDictionary *frame = [PGObservationTrace frameForScreen:screen];
        Require([PGObservationTrace screenFromFrame:frame error:NULL] != nil, @"capacity input must be a valid production frame");
        WriterCheck(^(PGObservationTrace *trace) {
            for(NSUInteger i = 0; i < 38; i++) @autoreleasepool {
                [trace recordScreen:screen stage:@"capture_end" uptime:100 + i];
            }
        }, ^(NSArray *records, NSUInteger bytes) {
            // Old production writes >32MiB and loses records here. All 38
            // original logical payloads must survive, plus header and footer.
            Require(records.count == 40 && bytes < 2 * 1024 * 1024, @"duplicate frames exhausted original file budget");
            Require([records.lastObject[@"payload"][@"complete"] boolValue] &&
                    [records.lastObject[@"payload"][@"rejected_records"] unsignedIntegerValue] == 0, @"missing complete footer");
            for(NSUInteger i = 1; i <= 38; i++)
                Require([records[i][@"payload"][@"frame"] isEqual:frame], @"reference lost original frame evidence");
        });
    });
    if(NSClassFromString(@"PGObservationTraceReader"))
    scenario(@"transport_rejects_missing_cross_run_forward_stale_and_chained_sources", ^{
        NSDictionary *frame = @{@"complete": @YES,
            @"nodes": @[[ @"x" stringByPaddingToLength:2048 withString:@"x" startingAtIndex:0]]};
        NSDictionary *header = @{@"trace_version": @2, @"run_id": @"run-a", @"task_id": @"same-task", @"sequence": @1,
            @"kind": @"trace_header", @"uptime": @100,
            @"payload": @{@"trace_version": @2, @"taskID": @"same-task", @"payload_codec": @"previous_payload_v1"}};
        NSDictionary *source = @{@"trace_version": @2, @"run_id": @"run-a", @"task_id": @"same-task", @"sequence": @2,
            @"kind": @"frame", @"uptime": @100, @"payload": @{@"frame": frame}};
        NSDictionary *reference = @{@"trace_version": @2, @"run_id": @"run-a", @"task_id": @"same-task", @"sequence": @3,
            @"kind": @"frame", @"uptime": @100, @"payload": @{},
            @"payload_references": @{@"frame": @{@"run_id": @"run-a", @"sequence": @2}}};
        for(NSNumber *target in @[@1, @3, @9, @YES])
        {
            id<PGTraceTransportDecoding> reader = TraceTransport();
            Require([reader decodeRecord:header error:NULL] != nil && [reader decodeRecord:source error:NULL] != nil, @"valid transport source rejected");
            NSMutableDictionary *bad = Clone(reference); bad[@"payload_references"][@"frame"][@"sequence"] = target;
            Require([reader decodeRecord:bad error:NULL] == nil, @"invalid reference accepted");
            Require([reader decodeRecord:reference error:NULL] == nil, @"decoder recovered after missing evidence");
        }
        for(NSString *mode in @[@"cross-run", @"missing", @"stale", @"chain"])
        {
            id<PGTraceTransportDecoding> reader = TraceTransport();
            Require([reader decodeRecord:header error:NULL] != nil, @"valid header rejected");
            NSMutableDictionary *inlineSource = Clone(source);
            if([mode isEqual:@"missing"]) inlineSource[@"payload"] = @{};
            Require([reader decodeRecord:inlineSource error:NULL] != nil, @"inline envelope rejected");
            NSMutableDictionary *bad = Clone(reference);
            if([mode isEqual:@"cross-run"]) bad[@"payload_references"][@"frame"][@"run_id"] = @"run-b";
            if([mode isEqual:@"stale"] || [mode isEqual:@"chain"])
            {
                NSMutableDictionary *third = Clone([mode isEqual:@"stale"] ? source : reference);
                third[@"sequence"] = @3;
                Require([reader decodeRecord:third error:NULL] != nil, @"valid third envelope rejected");
                bad[@"sequence"] = @4;
                if([mode isEqual:@"chain"]) bad[@"payload_references"][@"frame"][@"sequence"] = @3;
            }
            Require([reader decodeRecord:bad error:NULL] == nil, [@"invalid reference accepted: " stringByAppendingString:mode]);
        }
    });
    scenario(@"writer_invalid_frame_gap_and_incomplete_footer", ^{
        WriterCheck(^(PGObservationTrace *trace) { PGStepScreen *screen = Screen(Home(), @"Host.Invalid", 1); screen.captureStartedAt = NAN; [trace recordScreen:screen stage:@"invalid" uptime:100]; }, ^(NSArray *records, NSUInteger bytes) { CheckIncompleteWriter(records, bytes); });
    });
    scenario(@"writer_explicit_gap_forces_incomplete_footer", ^{
        WriterCheck(^(PGObservationTrace *trace) { [trace recordKind:@"gap" payload:@{@"reason": @"test_missing_input"} uptime:100]; }, ^(NSArray *records, NSUInteger bytes) { CheckIncompleteWriter(records, bytes); });
    });
    scenario(@"writer_two_mebibyte_record_budget", ^{
        WriterCheck(^(PGObservationTrace *trace) {
            NSString *value = [@"x" stringByPaddingToLength:32768 withString:@"x" startingAtIndex:0]; NSMutableDictionary *payload = [NSMutableDictionary dictionary];
            for(NSUInteger i = 0; i < 65; i++) payload[[NSString stringWithFormat:@"key%lu", (unsigned long)i]] = value;
            [trace recordKind:@"cache" payload:payload uptime:100];
        }, ^(NSArray *records, NSUInteger bytes) { CheckIncompleteWriter(records, bytes); });
    });
    scenario(@"writer_rolls_after_twenty_thousand_records_without_losing_input", ^{
        WriterCheck(^(PGObservationTrace *trace) { for(NSUInteger i = 0; i < 20005; i++) @autoreleasepool { [trace recordKind:@"cache" payload:@{@"index": @(i)} uptime:100 + i]; } }, ^(NSArray *records, NSUInteger bytes) {
            Require(records.count == 20007 && [records.lastObject[@"payload"][@"complete"] boolValue], @"single-segment count limit lost long-run records");
            for(NSUInteger i = 0; i < 20005; i++) Require([records[i + 1][@"payload"][@"index"] unsignedIntegerValue] == i, @"record order changed across segment boundary");
        });
    });
    scenario(@"writer_rolls_after_thirty_two_mebibytes_without_losing_input", ^{
        WriterCheck(^(PGObservationTrace *trace) {
            NSString *value = [@"x" stringByPaddingToLength:32700 withString:@"x" startingAtIndex:0]; NSMutableDictionary *payload = [NSMutableDictionary dictionary];
            for(NSUInteger i = 0; i < 30; i++) payload[[NSString stringWithFormat:@"k%lu", (unsigned long)i]] = value;
            for(NSUInteger i = 0; i < 38; i++) @autoreleasepool { [trace recordKind:@"cache" payload:payload uptime:100 + i]; }
        }, ^(NSArray *records, NSUInteger bytes) {
            Require(records.count == 40 && [records.lastObject[@"payload"][@"complete"] boolValue], @"single-segment byte limit lost changing observations");
            Require(bytes <= 32 * 1024 * 1024, @"rotation enlarged first segment past the original limit");
        });
    });
    for(NSString *kind in @[@"gate_input", @"execution_input"])
    scenario([@"writer_semantic_pairing_and_references_across_segment_after_" stringByAppendingString:kind], ^{
        NSString *directory = TempDirectory();
        @try {
            WriteSegmentedFixture(directory, kind);
            NSDictionary *manifest = SegmentManifest(directory);
            Require([manifest[@"segments"] count] == 2 && [manifest[@"complete"] boolValue], @"missing committed two-segment manifest");
            NSDictionary *segment = manifest[@"segments"][1];
            NSString *wire = [NSString stringWithContentsOfFile:[directory stringByAppendingPathComponent:segment[@"name"]] encoding:NSUTF8StringEncoding error:NULL];
            BOOL crossReference = NO;
            for(NSString *line in [wire componentsSeparatedByString:@"\n"])
            {
                if(!line.length) continue;
                NSDictionary *record = [NSJSONSerialization JSONObjectWithData:[line dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL];
                for(NSDictionary *reference in [record[@"payload_references"] allValues])
                    if([reference[@"sequence"] unsignedIntegerValue] < [segment[@"first_sequence"] unsignedIntegerValue]) crossReference = YES;
            }
            Require(crossReference, @"boundary did not exercise a prior-segment inline payload source");
        } @finally { [[NSFileManager defaultManager] removeItemAtPath:directory error:NULL]; }
    });
    scenario(@"writer_single_segment_budget_still_preserves_incomplete_tail", ^{
        NSString *directory = TempDirectory();
        @try {
            PGObservationTrace *trace = [[PGObservationTrace alloc] initWithDirectory:directory taskID:@"bounded" segmentLimit:1];
            for(NSUInteger i = 0; i < 20005; i++) @autoreleasepool { [trace recordKind:@"cache" payload:@{@"index": @(i)} uptime:100]; }
            [trace finishAt:101]; NSMutableArray *errors = [NSMutableArray array];
            NSArray *records = ReadRecords(trace.filePath, errors);
            Require(!errors.count && !trace.complete, @"budget exhaustion disappeared or storage became unreadable");
            CheckIncompleteWriter(records, [[[NSFileManager defaultManager] attributesOfItemAtPath:trace.filePath error:NULL] fileSize]);
            Require([SegmentManifest(directory)[@"segments"] count] == 1, @"configured total segment budget exceeded");
        } @finally { [[NSFileManager defaultManager] removeItemAtPath:directory error:NULL]; }
    });
    scenario(@"writer_total_segment_budget_remains_finite", ^{
        NSString *directory = TempDirectory();
        @try {
            PGObservationTrace *trace = [[PGObservationTrace alloc] initWithDirectory:directory taskID:@"bounded" segmentLimit:2];
            for(NSUInteger i = 0; i < 40005; i++) @autoreleasepool { [trace recordKind:@"cache" payload:@{@"index": @(i)} uptime:100]; }
            [trace finishAt:101]; NSMutableArray *errors = [NSMutableArray array];
            NSArray *records = ReadRecords(trace.filePath, errors);
            Require(!errors.count && records.count <= 40000 && !trace.complete &&
                ![records.lastObject[@"payload"][@"complete"] boolValue], @"total budget exhaustion was marked complete");
            Require([SegmentManifest(directory)[@"segments"] count] == 2, @"writer exceeded configured total budget");
        } @finally { [[NSFileManager defaultManager] removeItemAtPath:directory error:NULL]; }
    });
    NSString *storageFixture = TempDirectory();
    @try {
        WriteSegmentedFixture(storageFixture, @"execution_input");
        for(NSString *fault in @[@"missing_manifest", @"missing_part", @"bad_hash", @"unsafe_name", @"wrong_order", @"wrong_task", @"wrong_run", @"false_manifest", @"wrong_count", @"too_many_segments", @"duplicate_key", @"partial_part", @"symlink_part"])
        scenario([@"storage_rejects_" stringByAppendingString:fault], ^{
            NSString *directory = [TempDirectory() stringByAppendingPathComponent:@"copy"];
            NSFileManager *manager = [NSFileManager defaultManager];
            Require([manager copyItemAtPath:storageFixture toPath:directory error:NULL], @"copy fixture failed");
            @try {
                NSMutableDictionary *manifest = SegmentManifest(directory);
                NSString *manifestPath = [directory stringByAppendingPathComponent:@"peregrine-observations.manifest.json"];
                NSString *part = [directory stringByAppendingPathComponent:manifest[@"segments"][1][@"name"]];
                if([fault isEqual:@"missing_manifest"]) [manager removeItemAtPath:manifestPath error:NULL];
                else if([fault isEqual:@"missing_part"]) [manager removeItemAtPath:part error:NULL];
                else if([fault isEqual:@"partial_part"]) [@"{\"sequence\":" writeToFile:part atomically:YES encoding:NSUTF8StringEncoding error:NULL];
                else if([fault isEqual:@"symlink_part"]) { [manager removeItemAtPath:part error:NULL]; [manager createSymbolicLinkAtPath:part withDestinationPath:@"peregrine-observations.jsonl" error:NULL]; }
                else if([fault isEqual:@"duplicate_key"])
                {
                    NSString *raw = [NSString stringWithContentsOfFile:manifestPath encoding:NSUTF8StringEncoding error:NULL];
                    NSString *duplicate = [@"{\"complete\":false," stringByAppendingString:[raw substringFromIndex:1]];
                    [duplicate writeToFile:manifestPath atomically:YES encoding:NSUTF8StringEncoding error:NULL];
                }
                else
                {
                    if([fault isEqual:@"bad_hash"]) manifest[@"segments"][1][@"sha256"] = [@"0" stringByPaddingToLength:64 withString:@"0" startingAtIndex:0];
                    if([fault isEqual:@"unsafe_name"]) manifest[@"segments"][1][@"name"] = @"../outside.jsonl";
                    if([fault isEqual:@"wrong_order"]) [manifest[@"segments"] exchangeObjectAtIndex:0 withObjectAtIndex:1];
                    if([fault isEqual:@"wrong_task"]) manifest[@"task_id"] = @"another-task";
                    if([fault isEqual:@"wrong_run"]) manifest[@"run_id"] = @"another-run";
                    if([fault isEqual:@"false_manifest"]) manifest[@"complete"] = @NO;
                    if([fault isEqual:@"wrong_count"]) manifest[@"segments"][1][@"records"] = @1;
                    if([fault isEqual:@"too_many_segments"]) for(NSUInteger i = 0; i < 7; i++) [manifest[@"segments"] addObject:Clone(manifest[@"segments"][1])];
                    SaveSegmentManifest(directory, manifest);
                }
                NSMutableArray *errors = [NSMutableArray array];
                NSArray *records = ReadRecords([directory stringByAppendingPathComponent:@"peregrine-observations.jsonl"], errors);
                Require(errors.count > 0 && ![Replay(records, errors)[@"passed"] boolValue], @"corrupt storage was accepted as complete");
            } @finally { [manager removeItemAtPath:directory.stringByDeletingLastPathComponent error:NULL]; }
        });
    } @finally { [[NSFileManager defaultManager] removeItemAtPath:storageFixture error:NULL]; }
    AddTreeIntegrityReplayScenarios(scenario, fixtures);
    AddStructureReferenceScenarios(scenario);
    BOOL passed = YES; for(NSDictionary *result in results) if(![result[@"passed"] boolValue]) passed = NO;
    return @{@"mode": @"native_whitebox", @"passed": @(passed), @"fixture_provenance": @"host constructed normalized trees and events; no historical device observations", @"scenarios": results, @"fixture_traces": fixtures,
        @"structure_transport_wire": PGStructureWireFixture ?: @[], @"structure_transport_logical": PGStructureLogicalFixture ?: @[],
        @"replay_scope": @"production Gate calls and per-event Ledger outputs; device execution and scheduler are not replayed"};
}
int main(int argc, const char *argv[])
{
    @autoreleasepool {
        NSDictionary *report = nil;
        @try {
            if(argc == 3 && strcmp(argv[1], "--replay") == 0)
            { NSMutableArray *errors = [NSMutableArray array]; NSArray *records = ReadRecords([NSString stringWithUTF8String:argv[2]], errors); report = Replay(records, errors); }
            else if(argc == 4 && strcmp(argv[1], "--repack") == 0)
                report = RepackStructureTrace([NSString stringWithUTF8String:argv[2]], [NSString stringWithUTF8String:argv[3]]);
            else if(argc == 2 && strcmp(argv[1], "--structure-boundary-fixture") == 0)
                report = StructureReferenceBoundaryWriterReport();
            else if(argc == 4 && strcmp(argv[1], "--segmented-fixture") == 0)
                report = Replay(WriteSegmentedFixture([NSString stringWithUTF8String:argv[2]], [NSString stringWithUTF8String:argv[3]]), @[]);
            else if(argc == 2 && strcmp(argv[1], "--node-ownership-codec") == 0) report = NodeOwnershipTraceWhitebox();
            else if(argc == 2 && strcmp(argv[1], "--visibility-codec") == 0) report = VisibilityTraceWhitebox();
            else if(argc == 2 && strcmp(argv[1], "--tree-integrity-codec") == 0) report = TreeIntegrityTraceWhitebox();
            else if(argc == 1) report = Whitebox();
            else report = @{@"passed": @NO, @"complete": @NO, @"errors": @[@"usage: observation-trace [--replay peregrine-observations.jsonl]"]};
        } @catch(NSException *exception) { report = @{@"passed": @NO, @"complete": @NO, @"errors": @[exception.reason ?: exception.name]}; }
        NSData *data = [NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingSortedKeys error:NULL];
        if(data) { fwrite(data.bytes, 1, data.length, stdout); fputc('\n', stdout); }
        return [report[@"passed"] boolValue] ? 0 : 1;
    }
}
