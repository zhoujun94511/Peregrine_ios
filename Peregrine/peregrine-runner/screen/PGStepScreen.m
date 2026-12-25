#import "PGStepScreen.h"
#import "PGOperateChoice.h"
#import "PGScreenGrab.h"
#import "PGSnapshotTree.h"
#import "PGExclusionCover.h"
#import "PGVisualControlEvidence.h"
#import "PGEventLog.h"
#import "PGObservationTrace.h"
#import "PGHitTestEvidence.h"
#import "PGSourceDiagnostics.h"
#import "PGTreeIntegrity.h"
#import "PGSnapshotStructure.h"
#import "PGXCTestIdleBudget.h"
#import "PGScreenOCR.h"
#import "PGVisualIconDetector.h"
#import "PGVisualFingerprint.h"
#import <objc/message.h>

static PGElementNode *PGScaleNodeTree(PGElementNode *node, double sx, double sy)
{
    PGElementNode *copy = [[PGElementNode alloc] init];
    copy.type = node.type;
    copy.rawType = node.rawType;
    copy.identifier = node.identifier;
    copy.label = node.label;
    copy.value = node.value;
    copy.controller = node.controller;
    copy.path = node.path;
    copy.rect = (PGElementRect){
        (NSInteger)llround((double)node.rect.left * sx),
        (NSInteger)llround((double)node.rect.top * sy),
        MAX((NSInteger)0, (NSInteger)llround((double)node.rect.width * sx)),
        MAX((NSInteger)0, (NSInteger)llround((double)node.rect.height * sy))
    };
    copy.visible = node.visible;
    copy.interactive = node.interactive;
    copy.clickable = node.clickable;
    copy.scrollable = node.scrollable;
    copy.sheet = node.sheet;
    copy.enabled = node.enabled;
    // Unscaled hitTest point cannot stay attached when geometry is cleared on a scaled copy.
    copy.geometry = nil;
    copy.hitTest = nil;
    copy.visibility = node.visibility;
    copy.ownership = node.ownership;
    if(node.children.count > 0)
    {
        NSMutableArray<PGElementNode *> *children = [NSMutableArray arrayWithCapacity:node.children.count];
        for(PGElementNode *child in node.children)
        {
            [children addObject:PGScaleNodeTree(child, sx, sy)];
        }
        copy.children = children;
    }
    else
    {
        copy.children = @[];
    }
    return copy;
}

static NSArray<PGElementNode *> *PGScaleNodeList(NSArray<PGElementNode *> *nodes, CGSize fromSize, CGSize toSize)
{
    if(nodes.count == 0 || fromSize.width < 2 || fromSize.height < 2 || toSize.width < 2 || toSize.height < 2)
    {
        return nodes ?: @[];
    }
    double sx = toSize.width / fromSize.width;
    double sy = toSize.height / fromSize.height;
    NSMutableArray<PGElementNode *> *scaled = [NSMutableArray arrayWithCapacity:nodes.count];
    for(PGElementNode *node in nodes)
    {
        [scaled addObject:PGScaleNodeTree(node, sx, sy)];
    }
    return scaled;
}

// The fingerprint samples every 32nd pixel, so a toggled switch or a new badge can keep it.
static const NSInteger PGCachedTreeReuseLimit = 3;

// Fast content-and-geometry fingerprint used when lazy screenshot capture skips
// pixel rasterization on rich AX snapshots. Mixes visible type/id/label/value
// and quantized rect so scroll offsets and dynamic content changes produce
// distinct fingerprints without paying for a Retina screenshot.
static uint64_t PGContentGeometryFingerprint(NSArray<PGElementNode *> *nodes)
{
    if(nodes.count == 0) return 0;
    uint64_t h = 14695981039346656037ULL;
    NSArray<PGElementNode *> *flat = [PGElementNode flattenedNodes:nodes];
    for(PGElementNode *node in flat)
    {
        if(!node.visible) continue;
        NSString *piece = [NSString stringWithFormat:@"%@|%@|%@|%@|%ld,%ld,%ld,%ld",
            node.type ?: @"", node.identifier ?: @"", node.label ?: @"", node.value ?: @"",
            (long)(node.rect.left / 8), (long)(node.rect.top / 8),
            (long)(node.rect.width / 8), (long)(node.rect.height / 8)];
        NSData *utf8 = [piece dataUsingEncoding:NSUTF8StringEncoding];
        const uint8_t *bytes = utf8.bytes;
        for(NSUInteger i = 0; i < utf8.length; i++)
        {
            h ^= (uint64_t)bytes[i];
            h *= 1099511628211ULL;
        }
        h ^= 0xffULL;
        h *= 1099511628211ULL;
    }
    return h == 0 ? 1 : h;
}

@implementation PGStepSnapshot
@end

// Consecutive readable-but-empty AX reads before pixels take over. Real baseline apps show at most 9 in a row
// (transient loading/cover frames, handled by the cover logic); a game or canvas stays empty indefinitely.
static const NSUInteger PGPixelFallbackEmptyStreak = 10;
static const NSUInteger PGPixelFallbackReentryEmptyStreak = 3;

@implementation PGStepScreen
{
    NSArray<PGElementNode *> *_explorationNodes;
    PGStepSnapshot *_stepSnapshot;
    NSString *_traceCacheObservationID;
    NSData *_stepGray;
    NSInteger _cachedReuses;
    uint64_t _cachedFingerprint;
    NSArray<PGElementNode *> *_cachedNodes;
    NSString *_cachedActivity;
    BOOL _cachedOutside;
    BOOL _cachedPointTree;
    BOOL _cachedCorrectionDone;
    // Diagnostic provenance for this capture only; never changes cache policy.
    BOOL _captureReusedNodes;
    NSUInteger _emptyHierarchyStreak;
    BOOL _pixelFallbackSeen;
    NSUInteger _pixelFallbackAXBackoffCount;
    NSUInteger _slowAXSnapshotStreak;
    NSUInteger _slowAXBackoffCount;
    uint64_t _ocrStagnationFingerprint;
    NSUInteger _ocrStagnationCount;
    BOOL _ocrStagnationAdvanced;   // the snapshot path already counted this step
    BOOL _ocrStagnationDue;
    NSString *_captureNodeOrigin;
    BOOL _lastOCRAugmented;
    NSUInteger _lastOCRAddedNodes;
    BOOL _lastVisualDetectorAugmented;
    NSUInteger _lastVisualDetectorAddedNodes;
    BOOL _unstableSnapshot;
    BOOL _stubKeyboardVisible;
    CGFloat _stubKeyboardTopY;
    BOOL _stubKeyboardHasSubmit;
    __weak XCUIApplication *_lastApplication;
    CGSize _cachedScreenSize;
}
@synthesize nodes = _nodes;
@synthesize stepGray = _stepGray;
@synthesize lastOCRAugmented = _lastOCRAugmented;
@synthesize lastOCRAddedNodes = _lastOCRAddedNodes;
@synthesize lastVisualDetectorAugmented = _lastVisualDetectorAugmented;
@synthesize lastVisualDetectorAddedNodes = _lastVisualDetectorAddedNodes;
@synthesize unstableSnapshot = _unstableSnapshot;
- (void)setNodes:(NSArray<PGElementNode *> *)nodes
{
    _nodes = [nodes copy];
    _explorationNodes = nil;
}
- (NSArray<PGElementNode *> *)explorationNodes
{
    return _explorationNodes ?: self.nodes;
}

- (void)captureInApplication:(XCUIApplication *)application
                    stubAlive:(BOOL)stubAlive
                       client:(PGStubClient *)client
                         port:(NSInteger)port
                 snapshotMode:(BOOL)snapshotMode
                correctClicks:(BOOL)correctClicks
                 segmentation:(PGSegmentation *)segmentation
{
    self.observationID = NSUUID.UUID.UUIDString;
    self.captureStartedAt = NSProcessInfo.processInfo.systemUptime;
    self.nodes = nil;
    self.source = @"unknown";
    self.treeIntegrity = nil;
    self.snapshotStructure = nil;
    _captureReusedNodes = NO;
    self.pixelFallback = NO;
    _captureNodeOrigin = nil;
    _lastOCRAugmented = NO;
    _lastOCRAddedNodes = 0;
    _unstableSnapshot = NO;
    NSString *attemptedSource = stubAlive ? @"stub" : (snapshotMode ? @"snapshot" : (correctClicks ? @"combined" : @"screenshot"));
    BOOL captureFailed = NO;
    [self.eventLog traceKind:@"capture_begin" payload:@{@"observation_id": self.observationID, @"capture_started_uptime": @(self.captureStartedAt), @"stub": @(stubAlive), @"snapshot_mode": @(snapshotMode), @"correct_clicks": @(correctClicks)}];
    @try
    {
        self.pixelNodes = nil;
        self.pixelSize = CGSizeZero;
        self.image = nil;
        self.rawTree = nil;
        self.activity = nil;
        self.outside = NO;
        self.hierarchyInspected = NO;
        self.axSkipped = NO;
        self.hierarchyUnread = NO;
        self.stubBusy = NO;
        self.usePoints = NO;
        self.correctionDone = NO;
        self.fingerprint = 0;
        _stepSnapshot = nil;
        _stepGray = nil;
        _stubKeyboardVisible = NO;
        _stubKeyboardTopY = 0;
        _stubKeyboardHasSubmit = NO;
        _lastApplication = application;
        if(_cachedScreenSize.width >= 2 && _cachedScreenSize.height >= 2)
        {
            self.screenSize = _cachedScreenSize;
        }
        else
        {
            self.screenSize = application.frame.size;
            if(self.screenSize.width >= 2 && self.screenSize.height >= 2)
            {
                _cachedScreenSize = self.screenSize;
            }
        }
        if(stubAlive)
        {
            self.source = @"stub";
            self.usePoints = YES;
            NSError *stubError = nil;
            self.rawTree = [PGOperateChoice treeFromClient:client port:port error:&stubError];
            if([self.rawTree isKindOfClass:[NSArray class]] && [(NSArray *)self.rawTree count] > 0)
            {
                id firstRoot = [(NSArray *)self.rawTree firstObject];
                if([firstRoot isKindOfClass:[NSDictionary class]])
                {
                    id kb = ((NSDictionary *)firstRoot)[@"keyboard_state"];
                    if([kb isKindOfClass:[NSDictionary class]])
                    {
                        _stubKeyboardVisible = [kb[@"visible"] boolValue];
                        _stubKeyboardTopY = [kb[@"top_y"] doubleValue];
                        _stubKeyboardHasSubmit = [kb[@"has_submit"] boolValue];
                    }
                }
            }
            if(self.rawTree == nil && stubError != nil &&
               [stubError.domain isEqualToString:@"PGStubClient"] &&
               (stubError.code == -32000 || stubError.code == -32001))
            {
                self.stubBusy = YES;
            }
            PGTreeIntegrity *integrity=nil;
            NSArray<PGElementNode *> *nodes = [PGElementNode nodesFromResult:self.rawTree integrity:&integrity];
            self.treeIntegrity=integrity;
            self.activity = [PGOperateChoice activityInNodes:nodes];
            self.fingerprint = [PGElementNode fingerprintOfNodes:nodes];
            self.nodes = [self pointNodesClearOfExcluded:nodes];
            if(integrity!=nil && !integrity.isValid)
            {
                // Keep partial semantics for diagnostics, never as an action
                // source. No pixel segmentation or stale cache can repair it.
                self.hierarchyUnread=YES;
                self.usePoints=NO;
                [self discardTreeCache];
                return;
            }
            for(PGElementNode *node in [PGElementNode flattenedNodes:self.nodes])
            {
                if(node.sheet)
                {
                    self.outside = YES;
                    NSLog(@"foreground covered by sheet");
                    break;
                }
            }
            // Normal native Stub screens stay zero-screenshot fast. Only when the
            // Stub tree reveals a dominant opaque WebView/Flutter/Metal/GL canvas
            // with <= 1 semantic control inside the content band do we take an
            // on-demand frame so OCR + BlindGrid can explore inside that canvas.
            CGRect heterogeneousRect = CGRectZero;
            Class blindGridClass = NSClassFromString(@"PGBlindGridFallback");
            SEL canvasSel = NSSelectorFromString(@"stubHeterogeneousContentRectInNodes:screenSize:");
            if(!self.outside && blindGridClass != nil && [blindGridClass respondsToSelector:canvasSel])
            {
#if defined(__x86_64__)
                heterogeneousRect = ((CGRect (*)(id, SEL, NSArray<PGElementNode *> *, CGSize))objc_msgSend_stret)(blindGridClass, canvasSel, self.nodes, self.screenSize);
#else
                heterogeneousRect = ((CGRect (*)(id, SEL, NSArray<PGElementNode *> *, CGSize))objc_msgSend)(blindGridClass, canvasSel, self.nodes, self.screenSize);
#endif
            }
            if(!self.outside && !CGRectIsEmpty(heterogeneousRect))
            {
                UIImage *canvasImage = nil;
                if(self.snapshotIdleWaitLimit > 0)
                {
                    __block UIImage *captured = nil;
                    [[PGXCTestIdleBudget runtimeBudget] performWithLimit:self.snapshotIdleWaitLimit block:^{
                        captured = [PGScreenGrab uprightScreenshotOfApplication:application];
                    }];
                    canvasImage = captured;
                }
                else
                {
                    canvasImage = [PGScreenGrab uprightScreenshotOfApplication:application];
                }
                if(canvasImage != nil)
                {
                    NSInteger canvasW = 0, canvasH = 0;
                    self.image = canvasImage;
                    NSData *canvasGray = [PGScreenGrab grayDataFromImage:canvasImage width:&canvasW height:&canvasH];
                    _stepGray = canvasGray;
                    self.pixelSize = CGSizeMake(canvasW, canvasH);
                    [self syncScreenSizeOrientationWithPixelSize:self.pixelSize];
                    [self applyScreenOCRIfNeededWithGray:canvasGray pixelSize:self.pixelSize fingerprint:self.fingerprint];
                    [self applyVisualIconDetectorIfNeededWithPixelSize:self.pixelSize fingerprint:self.fingerprint];
                }
            }
            return;
        }
        if(!snapshotMode && correctClicks)
        {
            // Fast path for combined mode on uninstrumented apps: fetch the AX
            // snapshot first and only take a Retina screenshot + grayscale pass
            // when the snapshot is sparse, unoperable, or triggers Vision OCR.
            PGStepSnapshot *snapshot = [self snapshotInApplication:application];
            self.axSkipped = snapshot.axSkipped;
            self.hierarchyInspected = snapshot.failure == nil && !snapshot.axSkipped;
            self.hierarchyUnread = snapshot.failure != nil;
            if(snapshot.outside)
            {
                self.outside = YES;
                self.source = @"snapshot-outside";
                self.nodes = @[];
                self.usePoints = NO;
                if(snapshot.pageName.length > 0) self.activity = snapshot.pageName;
                return;
            }
            if(snapshot.failure != nil || snapshot.nodes.count == 0)
            {
                self.hierarchyInspected = NO;
                self.hierarchyUnread = YES;
                self.nodes = @[];
                self.usePoints = NO;
                // A readable but empty tree on a foreground app is typically a game/canvas, not a cover.
                if(snapshot.failure == nil) [self adoptPixelFallbackForEmptyHierarchyWithSegmentation:segmentation];
                return;
            }
            uint64_t structuralFP = PGContentGeometryFingerprint(snapshot.nodes);
            self.fingerprint = structuralFP;
            if([self adoptOperableSnapshot:snapshot.nodes pageName:snapshot.pageName fingerprint:structuralFP])
            {
                BOOL needHoles = _explorationNodes.count < 4 && segmentation != nil;
                BOOL needOCR = self.screenOCR != nil && self.screenOCR.enabled &&
                    [PGScreenOCR shouldTriggerForSource:self.source nodes:self.nodes screenSize:self.screenSize triggerReason:NULL];
                // Without this, a snapshot page whose tree looks "semantically sufficient" never reaches OCR (nor the
                // stagnation counter), so a custom-drawn Skip/Start CTA stays invisible forever.
                [self advanceOCRStagnationForFingerprint:structuralFP];
                _ocrStagnationAdvanced = YES;
                if(!needOCR && _ocrStagnationDue && self.screenOCR != nil && self.screenOCR.enabled) needOCR = YES;
                BOOL needVisual = self.visualDetector != nil && self.visualDetector.enabled &&
                    [PGVisualIconDetector shouldTriggerForSource:self.source nodes:self.nodes ocrAddedNodes:0 screenSize:self.screenSize triggerReason:NULL];
                if(needHoles || needOCR || needVisual)
                {
                    NSInteger pw = 0, ph = 0;
                    UIImage *img = [self ensureScreenshot];
                    NSData *lazyGray = img != nil ? [PGScreenGrab grayDataFromImage:img width:&pw height:&ph] : nil;
                    _stepGray = lazyGray;
                    self.pixelSize = CGSizeMake(pw, ph);
                    [self syncScreenSizeOrientationWithPixelSize:self.pixelSize];
                    uint64_t pixFP = lazyGray != nil ? [PGScreenGrab hashGray:lazyGray.bytes width:pw height:ph] : structuralFP;
                    if(pixFP != 0) self.fingerprint = pixFP;
                    if(needHoles && lazyGray != nil && pw > 1 && ph > 1)
                    {
                        NSArray<PGElementNode *> *rawHoles = [PGScreenGrab nodesFromGray:lazyGray.bytes width:pw height:ph segmentation:segmentation];
                        // Drop status-bar band pixel blobs (clock, Dynamic Island, Wi-Fi, battery).
                        NSInteger statusBarLimitPx = (NSInteger)llround((double)ph * 0.065);
                        NSMutableArray<PGElementNode *> *holes = [NSMutableArray arrayWithCapacity:rawHoles.count];
                        for(PGElementNode *h in rawHoles)
                        {
                            if(h.rect.top + h.rect.height <= statusBarLimitPx) continue;
                            [holes addObject:h];
                        }
                        NSArray<PGElementNode *> *merged = [self pointNodesClearOfExcluded:[PGSnapshotTree nodesByAddingHoles:holes toSnapshotNodes:self.nodes pixelSize:CGSizeMake(pw, ph) screenSize:self.screenSize]];
                        if(merged.count > self.nodes.count)
                        {
                            self.nodes = merged;
                            NSArray<PGElementNode *> *mergedOperable = [self operableSnapshotNodes:merged];
                            if(mergedOperable.count > 0) _explorationNodes = [mergedOperable copy];
                            if(self.fingerprint != 0) _cachedNodes = self.nodes;
                        }
                    }
                    if(needOCR)
                    {
                        [self applyScreenOCRIfNeededWithGray:lazyGray pixelSize:CGSizeMake(pw, ph) fingerprint:self.fingerprint];
                    }
                    [self applyVisualIconDetectorIfNeededWithPixelSize:CGSizeMake(pw, ph) fingerprint:self.fingerprint];
                    if(self.fingerprint != 0) _cachedNodes = self.nodes;
                }
                _ocrStagnationAdvanced = NO;
                return;
            }
        }
        NSInteger pixelWidth = 0;
        NSInteger pixelHeight = 0;
        UIImage *capturedImage = [self ensureScreenshot];
        NSData *gray = [PGScreenGrab grayDataFromImage:capturedImage width:&pixelWidth height:&pixelHeight];
        _stepGray = gray;
        uint64_t fingerprint = [PGScreenGrab hashGray:gray.bytes width:pixelWidth height:pixelHeight];
        self.fingerprint = fingerprint;
        self.pixelSize = CGSizeMake(pixelWidth, pixelHeight);
        [self syncScreenSizeOrientationWithPixelSize:self.pixelSize];
        if(snapshotMode)
        {
            [self captureSnapshot:application gray:gray width:pixelWidth height:pixelHeight fingerprint:fingerprint segmentation:segmentation];
            return;
        }
        [self captureScreenshot:application gray:gray width:pixelWidth height:pixelHeight fingerprint:fingerprint correctClicks:correctClicks segmentation:segmentation];
    }
    @catch(NSException *exception)
    {
        captureFailed = YES;
        self.nodes = nil;
        [self.eventLog traceKind:@"capture_failure" payload:@{@"observation_id": self.observationID ?: @"", @"exception": exception.name ?: @"unknown"}];
        @throw;
    }
    @finally
    {
        double captureMillis=(NSProcessInfo.processInfo.systemUptime-self.captureStartedAt)*1000.0;
        BOOL sourceFailed=captureFailed || _stepSnapshot.failure != nil;
        if(!sourceFailed && !self.hierarchyUnread && self.treeIntegrity==nil && !stubAlive)
            self.treeIntegrity=[PGTreeIntegrity validIntegrity];
        sourceFailed=sourceFailed || (self.treeIntegrity!=nil && !self.treeIntegrity.isValid);
        if(!self.hierarchyUnread && !self.pixelFallback && self.nodes.count > 0) _emptyHierarchyStreak = 0;
        // These are source-time point observations, including cached/unknown
        // nodes. They are not new UIKit probes or a promise of future delivery.
        [self.eventLog recordEventType:@"observation_hit_test" fields:@{
            @"observation_id": self.observationID ?: @"", @"source": self.source ?: @"unknown",
            @"readable": !sourceFailed && self.nodes.count > 0 ? @YES : @NO, @"basis": @"source_time_point",
            @"counts": [PGHitTestEvidence countsInNodes:self.nodes]}];
        NSMutableDictionary *sourceFields=[[PGSourceDiagnostics observationFieldsForSource:self.source
            rawTree:self.rawTree nodes:self.nodes failed:sourceFailed
            durationMillis:captureMillis] mutableCopy];
        sourceFields[@"observation_id"]=self.observationID ?: @"";
        sourceFields[@"attempted_source"]=attemptedSource;
        if(self.treeIntegrity!=nil) sourceFields[@"tree_integrity"]=[self.treeIntegrity fields];
        sourceFields[@"hierarchy_status"]=_stepSnapshot == nil ? @"not_attempted" :
            (_stepSnapshot.failure != nil ? @"failed" : (_stepSnapshot.nodes.count > 0 ? @"available" : @"unavailable"));
        sourceFields[@"nodes_reused"]=_captureReusedNodes && self.nodes.count > 0 ? @YES : @NO;
        sourceFields[@"exploration_nodes"]=@([PGElementNode flattenedNodes:self.explorationNodes].count);
        sourceFields[@"node_origin_observation_id"]=self.nodes.count == 0 ? (id)NSNull.null :
            (_captureReusedNodes ? (_captureNodeOrigin ?: (id)NSNull.null) : (self.observationID ?: (id)NSNull.null));
        [self.eventLog recordEventType:@"observation_source" fields:sourceFields];
        [self.eventLog.observationTrace recordScreen:self stage:@"capture_end" uptime:[self.eventLog currentUptime]];
        [self recordTraceCache:@"capture_end"];
    }
}

- (NSArray<PGElementNode *> *)pointNodesClearOfExcluded:(NSArray<PGElementNode *> *)nodes
{
    if(self.exclusion.names.count == 0)
    {
        return nodes;
    }
    return [self nodes:nodes clearOfCovers:[self.exclusion coversInNodes:nodes]];
}

- (NSArray<PGElementNode *> *)pixelNodesClearOfExcluded:(NSArray<PGElementNode *> *)nodes application:(XCUIApplication *)application
{
    if(self.exclusion.names.count == 0)
    {
        return nodes;
    }
    return [self nodes:nodes clearOfCovers:[PGExclusionCover coversForExclusion:self.exclusion inApplication:application pixelSize:self.pixelSize screenSize:self.screenSize]];
}

- (NSArray<PGElementNode *> *)nodes:(NSArray<PGElementNode *> *)nodes clearOfCovers:(NSArray<PGElementNode *> *)covers
{
    NSInteger before = [PGElementNode flattenedNodes:nodes].count;
    NSArray<PGElementNode *> *kept = [self.exclusion nodes:nodes clearOfCovers:covers];
    NSInteger dropped = before - (NSInteger)[PGElementNode flattenedNodes:kept].count;
    if(dropped > 0)
    {
        NSLog(@"exclude elements covers %lu dropped %ld", (unsigned long)covers.count, (long)dropped);
    }
    return kept;
}

- (nullable UIImage *)ensureScreenshot
{
    if(self.image != nil) return self.image;
    XCUIApplication *application = _lastApplication;
    if(application == nil) return nil;
    if(self.snapshotIdleWaitLimit > 0)
    {
        __block UIImage *captured = nil;
        [[PGXCTestIdleBudget runtimeBudget] performWithLimit:self.snapshotIdleWaitLimit block:^{
            captured = [PGScreenGrab uprightScreenshotOfApplication:application];
        }];
        self.image = captured;
    }
    else
    {
        self.image = [PGScreenGrab uprightScreenshotOfApplication:application];
    }
    return self.image;
}

- (void)rememberOutsidePage:(NSString *)pageName fingerprint:(uint64_t)fingerprint
{
    _cachedFingerprint = fingerprint;
    _cachedNodes = @[];
    _traceCacheObservationID = self.observationID;
    _cachedActivity = pageName;
    _cachedOutside = YES;
    _cachedPointTree = NO;
    self.outside = YES;
    self.hierarchyInspected = YES;
    self.source = @"snapshot-outside";
    if(pageName.length > 0)
    {
        self.activity = pageName;
    }
    [self.eventLog.observationTrace recordScreen:self stage:@"outside_derived" uptime:[self.eventLog currentUptime]];
    [self recordTraceCache:@"store_outside"];
}

- (void)rememberCorrectedNodes:(NSArray<PGElementNode *> *)nodes activity:(NSString *)activity fingerprint:(uint64_t)fingerprint
{
    nodes = [self pointNodesClearOfExcluded:nodes];
    self.nodes = nodes;
    self.usePoints = YES;
    self.source = @"corrected";
    self.correctionDone = YES;
    if(activity.length > 0)
    {
        self.activity = activity;
    }
    _cachedFingerprint = fingerprint;
    _cachedNodes = nodes;
    _traceCacheObservationID = self.observationID;
    _cachedActivity = self.activity;
    _cachedOutside = NO;
    _cachedPointTree = YES;
    _cachedCorrectionDone = YES;
    [self.eventLog.observationTrace recordScreen:self stage:@"corrected_derived" uptime:[self.eventLog currentUptime]];
    [self recordTraceCache:@"store_correction"];
}

- (void)rememberCorrectionAttempted
{
    self.correctionDone = YES;
    _cachedCorrectionDone = YES;
    [self recordTraceCache:@"correction_attempted"];
}

- (void)recordTraceCache:(NSString *)action
{
    [self.eventLog traceKind:@"cache" payload:@{@"action": action,
        @"observation_id": self.observationID ?: @"", @"source_observation_id": _traceCacheObservationID ?: @"",
        @"reuses": @(_cachedReuses), @"point_tree": @(_cachedPointTree), @"outside": @(_cachedOutside)}];
}

- (void)discardTreeCache
{
    _cachedFingerprint = 0;
    _cachedNodes = nil;
    _traceCacheObservationID = nil;
    _cachedReuses = 0;
    [self recordTraceCache:@"discard"];
}

- (PGStepSnapshot *)snapshotInApplication:(XCUIApplication *)application
{
    if(_stepSnapshot != nil)
    {
        [self.eventLog.observationTrace recordSnapshot:_stepSnapshot screen:self reused:YES uptime:[self.eventLog currentUptime]];
        return _stepSnapshot;
    }
    // Pure-canvas OR slow-AX IPC backoff:
    // 1) Pure-canvas apps with >= PGPixelFallbackEmptyStreak consecutive empty AX trees; OR
    // 2) Bloated/animated pages (e.g. reader/video trees taking >= 8s per AX snapshot for >= 2 steps).
    // Probe real XCTAutomationSupport every 4th step while letting the 3 intervening steps run
    // at ~50ms via screenshot + OCR + Visual Detector so exploration stays responsive and can
    // escape the slow page; once leaving the slow page (< 4s), streak resets automatically.
    BOOL emptyBackoff = _pixelFallbackSeen && _emptyHierarchyStreak >= PGPixelFallbackEmptyStreak;
    BOOL slowBackoff = _slowAXSnapshotStreak >= 2;
    if((emptyBackoff || slowBackoff) && !self.forceFullAXProbe &&
       application.state == XCUIApplicationStateRunningForeground)
    {
        NSUInteger backoffStep = emptyBackoff ? ++_pixelFallbackAXBackoffCount : ++_slowAXBackoffCount;
        if((backoffStep % 4) != 0)
        {
            PGStepSnapshot *fastEmpty = [[PGStepSnapshot alloc] init];
            fastEmpty.nodes = @[];
            fastEmpty.outside = NO;
            fastEmpty.bodyAvailable = NO;
            fastEmpty.axSkipped = YES;
            fastEmpty.elapsedMillis = 0;
            [self.eventLog.observationTrace recordSnapshot:fastEmpty screen:self reused:YES uptime:[self.eventLog currentUptime]];
            _stepSnapshot = fastEmpty;
            return fastEmpty;
        }
    }
    else
    {
        _pixelFallbackAXBackoffCount = 0;
        _slowAXBackoffCount = 0;
    }
    PGStepSnapshot *snapshot = [[PGStepSnapshot alloc] init];
    NSString *pageName = nil;
    BOOL outside = NO;
    BOOL navigationOnly = NO;
    BOOL bodyAvailable = NO;
    NSArray<NSString *> *bodyTextPaths = nil;
    PGSnapshotStructure *structure = nil;
    NSDate *started = [NSDate date];
    @try {
        // Raw structure currently serves observation diagnostics only. Normal
        // exploration must not pay for a second walk/copy of the public tree.
        __block NSArray<PGElementNode *> *rawSnapshotNodes = nil;
        __block NSString *capturedPage = nil;
        __block BOOL capturedOutside = NO;
        __block BOOL capturedNavigationOnly = NO;
        __block BOOL capturedBodyAvailable = NO;
        __block NSArray<NSString *> *capturedBodyTextPaths = nil;
        __block PGSnapshotStructure *capturedStructure = nil;
        __block BOOL capturedKeyboardVisible = NO;
        __block CGFloat capturedKeyboardTopY = 0;
        __block BOOL capturedKeyboardHasSubmit = NO;
        void (^readSnapshot)(void) = ^{
            if([PGSnapshotTree respondsToSelector:@selector(nodesFromApplication:pageName:outsideApp:navigationOnly:bodyAvailable:exclusion:bodyTextPaths:structure:keyboardVisible:keyboardTopY:keyboardHasSubmit:)])
            {
                rawSnapshotNodes = [PGSnapshotTree nodesFromApplication:application pageName:&capturedPage outsideApp:&capturedOutside navigationOnly:&capturedNavigationOnly bodyAvailable:&capturedBodyAvailable exclusion:self.exclusion bodyTextPaths:&capturedBodyTextPaths structure:self.eventLog.observationTrace ? &capturedStructure : NULL keyboardVisible:&capturedKeyboardVisible keyboardTopY:&capturedKeyboardTopY keyboardHasSubmit:&capturedKeyboardHasSubmit];
            }
            else
            {
                rawSnapshotNodes = [PGSnapshotTree nodesFromApplication:application pageName:&capturedPage outsideApp:&capturedOutside navigationOnly:&capturedNavigationOnly bodyAvailable:&capturedBodyAvailable exclusion:self.exclusion bodyTextPaths:&capturedBodyTextPaths structure:self.eventLog.observationTrace ? &capturedStructure : NULL];
            }
        };
        BOOL beforeForeground = application.state == XCUIApplicationStateRunningForeground;
        @try {
            if(self.snapshotIdleWaitLimit > 0)
                [[PGXCTestIdleBudget runtimeBudget] performWithLimit:self.snapshotIdleWaitLimit block:readSnapshot];
            else readSnapshot();
        } @finally {
            pageName = capturedPage; outside = capturedOutside; navigationOnly = capturedNavigationOnly;
            bodyAvailable = capturedBodyAvailable; bodyTextPaths = capturedBodyTextPaths; structure = capturedStructure;
            snapshot.keyboardVisible = capturedKeyboardVisible;
            snapshot.keyboardTopY = capturedKeyboardTopY;
            snapshot.keyboardHasSubmit = capturedKeyboardHasSubmit;
        }
        BOOL afterForeground = application.state == XCUIApplicationStateRunningForeground;
        if(beforeForeground && !afterForeground && !outside && rawSnapshotNodes.count > 0)
        {
            _unstableSnapshot = YES;
            [self.eventLog recordEventType:@"unstable_snapshot" fields:@{
                @"observation_id": self.observationID ?: @"",
                @"page": pageName ?: @""
            }];
        }
        snapshot.nodes = [self pointNodesClearOfExcluded:rawSnapshotNodes];
        snapshot.navigationOnly = @(navigationOnly);
        snapshot.bodyAvailable = bodyAvailable;
        snapshot.sourceObservationID = self.observationID;
        if(!outside)
        {
            NSUInteger promoted = 0;
            snapshot.nodes = [PGVisualControlEvidence nodes:snapshot.nodes gray:_stepGray
                width:(NSInteger)self.pixelSize.width height:(NSInteger)self.pixelSize.height
                screenSize:self.screenSize promoted:&promoted];
            if(promoted > 0)
                [self.eventLog recordEventType:@"visual_control_evidence" fields:@{
                    @"source": @"filled_static_text", @"promoted": @(promoted), @"fingerprint": @(self.fingerprint)
                }];
        }
        // Visual promotion can turn a StaticText into a control after the
        // converter assigned paths. Such text no longer qualifies as an anchor.
        if(bodyTextPaths != nil)
        {
            NSSet *eligible = [NSSet setWithArray:bodyTextPaths];
            NSMutableArray *retained = [NSMutableArray array];
            for(PGElementNode *node in snapshot.nodes)
                if([eligible containsObject:node.path] && [node.type isEqual:@"StaticText"] &&
                   !node.clickable && !node.interactive) [retained addObject:node.path];
            snapshot.bodyTextPaths = retained;
        }
    } @catch (NSException *exception) {
        snapshot.failure = exception.reason ?: exception.name;
        snapshot.nodes = @[];
        outside = NO;
        pageName = nil;
    }
    [self.eventLog recordEventType:@"observation_enabled" fields:@{
        @"observation_id": self.observationID ?: @"", @"source": @"snapshot",
        @"readable": @(snapshot.failure == nil), @"counts": [PGSnapshotTree enabledCountsInNodes:snapshot.nodes]}];
    snapshot.elapsedMillis = (NSInteger)([[NSDate date] timeIntervalSinceDate:started] * 1000.0);
    if(!outside && snapshot.failure == nil && snapshot.elapsedMillis >= 8000)
    {
        _slowAXSnapshotStreak += 1;
    }
    else if(outside || snapshot.elapsedMillis < 4000)
    {
        _slowAXSnapshotStreak = 0;
    }
    snapshot.pageName = pageName;
    snapshot.outside = outside;
    snapshot.structure = structure;
    self.snapshotStructure = structure;
    if(structure) [self.eventLog recordEventType:@"observation_structure" fields:@{
        @"observation_id":self.observationID ?: @"",@"generation":structure.generation,
        @"status":structure.status,@"reasons":structure.reasons,@"raw_nodes":@(structure.nodes.count),
        @"snapshot_ms":@(snapshot.elapsedMillis),@"interaction_scope":@"unknown"}];
    _stepSnapshot = snapshot;
    [self.eventLog.observationTrace recordSnapshot:snapshot screen:self reused:NO uptime:[self.eventLog currentUptime]];
    return snapshot;
}

- (PGStepSnapshot *)capturedSnapshot
{
    return _stepSnapshot;
}

- (BOOL)keyboardVisible
{
    return [self.source isEqualToString:@"stub"] ? _stubKeyboardVisible : _stepSnapshot.keyboardVisible;
}

- (CGFloat)keyboardTopY
{
    return [self.source isEqualToString:@"stub"] ? _stubKeyboardTopY : _stepSnapshot.keyboardTopY;
}

- (BOOL)keyboardHasSubmit
{
    return [self.source isEqualToString:@"stub"] ? _stubKeyboardHasSubmit : _stepSnapshot.keyboardHasSubmit;
}

- (BOOL)reuseCacheFor:(uint64_t)fingerprint
{
    if(fingerprint == 0 || fingerprint != _cachedFingerprint || _cachedNodes == nil)
    {
        _cachedReuses = 0;
        return NO;
    }
    if(_cachedReuses >= PGCachedTreeReuseLimit)
    {
        _cachedReuses = 0;
        return NO;
    }
    _cachedReuses += 1;
    return YES;
}

- (void)captureSnapshot:(XCUIApplication *)application
                   gray:(NSData *)gray
                  width:(NSInteger)pixelWidth
                 height:(NSInteger)pixelHeight
            fingerprint:(uint64_t)fingerprint
           segmentation:(PGSegmentation *)segmentation
{
    self.usePoints = YES;
    PGStepSnapshot *snapshot = [self snapshotInApplication:application];
    if(snapshot.failure != nil)
    {
        NSLog(@"snapshot failed %@", snapshot.failure);
    }
    NSString *pageName = snapshot.pageName;
    BOOL outside = snapshot.outside;
    NSArray<PGElementNode *> *nodes = snapshot.nodes;
    self.axSkipped = snapshot.axSkipped;
    self.hierarchyInspected = snapshot.failure == nil && !snapshot.axSkipped;
    self.hierarchyUnread = snapshot.failure != nil;
    if(outside)
    {
        NSLog(@"snapshot outside page %@", pageName);
        self.source = @"snapshot-outside";
        self.nodes = @[];
        self.outside = YES;
        self.activity = pageName;
        _cachedFingerprint = fingerprint;
        _cachedNodes = @[];
        _traceCacheObservationID = self.observationID;
        _cachedActivity = pageName;
        _cachedOutside = YES;
        _cachedPointTree = NO;
        return;
    }
    // A snapshot object with no nodes is not a screen that was read. An empty array must not clear a cover timer.
    if(nodes.count == 0)
    {
        self.hierarchyInspected = NO;
        self.hierarchyUnread = YES;
        self.nodes = @[];
        self.usePoints = NO;
        if(snapshot.failure == nil) [self adoptPixelFallbackForEmptyHierarchyWithSegmentation:segmentation];
        return;
    }
    // The hierarchy has already been read this step. Reusing an older point
    // tree here would hide moved/rebound controls from gates and readiness.
    self.source = @"snapshot";
    NSArray<PGElementNode *> *holes = [PGScreenGrab nodesFromGray:gray.bytes width:pixelWidth height:pixelHeight segmentation:segmentation];
    self.nodes = [self pointNodesClearOfExcluded:[PGSnapshotTree nodesByAddingHoles:holes toSnapshotNodes:nodes pixelSize:CGSizeMake(pixelWidth, pixelHeight) screenSize:self.screenSize]];
    self.activity = pageName;
    [self applyScreenOCRIfNeededWithGray:gray pixelSize:CGSizeMake(pixelWidth, pixelHeight) fingerprint:fingerprint];
    [self applyVisualIconDetectorIfNeededWithPixelSize:CGSizeMake(pixelWidth, pixelHeight) fingerprint:fingerprint];
    _cachedFingerprint = fingerprint;
    _cachedNodes = self.nodes;
    _traceCacheObservationID = self.observationID;
    _cachedActivity = self.activity;
    _cachedOutside = NO;
    _cachedPointTree = YES;
}

// Keep the existing candidate size limit separate from the full evidence tree.
- (NSArray<PGElementNode *> *)operableSnapshotNodes:(NSArray<PGElementNode *> *)nodes
{
    NSMutableArray<PGElementNode *> *kept = [NSMutableArray array];
    BOOL interactive = NO;
    for(PGElementNode *node in [self pointNodesClearOfExcluded:nodes])
    {
        BOOL visualSynthetic = [node.type isEqualToString:@"ocr-button"] ||
                               [node.path hasPrefix:@"ocr/"] ||
                               [node.path hasPrefix:@"ocr-"] ||
                               [node.identifier hasPrefix:@"visual-icon:"];
        NSInteger minHeight = visualSynthetic ? 12 : 20;
        if(node.rect.height < minHeight)
        {
            continue;
        }
        [kept addObject:node];
        if(node.interactive)
        {
            interactive = YES;
        }
    }
    return interactive ? kept : @[];
}

- (BOOL)adoptOperableSnapshot:(NSArray<PGElementNode *> *)nodes pageName:(NSString *)pageName fingerprint:(uint64_t)fingerprint
{
    NSArray<PGElementNode *> *operable = [self operableSnapshotNodes:nodes];
    if(operable.count == 0)
    {
        return NO;
    }
    self.nodes = [self pointNodesClearOfExcluded:nodes];
    _explorationNodes = [operable copy];
    self.usePoints = YES;
    self.correctionDone = YES;
    self.source = @"snapshot";
    self.outside = NO;
    self.hierarchyInspected = YES;
    self.hierarchyUnread = NO;
    if(pageName.length > 0)
    {
        self.activity = pageName;
    }
    if(fingerprint != 0)
    {
        _cachedFingerprint = fingerprint;
        _cachedNodes = self.nodes;
        _traceCacheObservationID = self.observationID;
        _cachedActivity = self.activity;
        _cachedOutside = NO;
        _cachedPointTree = YES;
        _cachedCorrectionDone = YES;
    }
    return YES;
}

- (void)captureScreenshot:(XCUIApplication *)application
                     gray:(NSData *)gray
                    width:(NSInteger)pixelWidth
                   height:(NSInteger)pixelHeight
              fingerprint:(uint64_t)fingerprint
            correctClicks:(BOOL)correctClicks
             segmentation:(PGSegmentation *)segmentation
{
    PGStepSnapshot *snapshot = [self snapshotInApplication:application];
    self.axSkipped = snapshot.axSkipped;
    self.hierarchyInspected = snapshot.failure == nil && !snapshot.axSkipped;
    self.hierarchyUnread = snapshot.failure != nil;
    if(snapshot.outside)
    {
        self.outside = YES;
        self.source = @"snapshot-outside";
        self.nodes = @[];
        self.usePoints = NO;
        if(snapshot.pageName.length > 0)
        {
            self.activity = snapshot.pageName;
        }
        if(fingerprint != 0)
        {
            _cachedFingerprint = fingerprint;
            _cachedNodes = @[];
            _traceCacheObservationID = self.observationID;
            _cachedActivity = self.activity;
            _cachedOutside = YES;
            _cachedPointTree = NO;
            _cachedCorrectionDone = YES;
        }
        return;
    }
    if(snapshot.failure != nil || snapshot.nodes.count == 0)
    {
        self.hierarchyInspected = NO;
        self.hierarchyUnread = YES;
        self.nodes = @[];
        self.usePoints = NO;
        if(snapshot.failure == nil) [self adoptPixelFallbackForEmptyHierarchyWithSegmentation:segmentation];
        return;
    }
    if(correctClicks && [self adoptOperableSnapshot:snapshot.nodes pageName:snapshot.pageName fingerprint:fingerprint])
    {
        // On hybrid/WebView/Canvas/Metal screens where AX only exposes chrome or
        // a sparse subset of controls, supplement uncovered non-disabled holes.
        if(_explorationNodes.count < 4 && gray != nil && segmentation != nil && pixelWidth > 1 && pixelHeight > 1)
        {
            NSArray<PGElementNode *> *holes = [PGScreenGrab nodesFromGray:gray.bytes width:pixelWidth height:pixelHeight segmentation:segmentation];
            NSArray<PGElementNode *> *merged = [self pointNodesClearOfExcluded:[PGSnapshotTree nodesByAddingHoles:holes toSnapshotNodes:self.nodes pixelSize:CGSizeMake(pixelWidth, pixelHeight) screenSize:self.screenSize]];
            if(merged.count > self.nodes.count)
            {
                self.nodes = merged;
                NSArray<PGElementNode *> *mergedOperable = [self operableSnapshotNodes:merged];
                if(mergedOperable.count > 0) _explorationNodes = [mergedOperable copy];
                if(fingerprint != 0) _cachedNodes = self.nodes;
            }
        }
        [self applyScreenOCRIfNeededWithGray:gray pixelSize:CGSizeMake(pixelWidth, pixelHeight) fingerprint:fingerprint];
        [self applyVisualIconDetectorIfNeededWithPixelSize:CGSizeMake(pixelWidth, pixelHeight) fingerprint:fingerprint];
        if(fingerprint != 0) _cachedNodes = self.nodes;
        return;
    }
    if(correctClicks && !_cachedOutside && !_cachedPointTree && _cachedNodes.count > 0 && [self reuseCacheFor:fingerprint])
    {
        _captureReusedNodes = YES;
        _captureNodeOrigin = _traceCacheObservationID;
        self.nodes = _cachedNodes;
        self.activity = snapshot.pageName.length > 0 ? snapshot.pageName : _cachedActivity;
        self.outside = NO;
        self.hierarchyInspected = YES;
        self.hierarchyUnread = NO;
        self.usePoints = _cachedPointTree;
        self.correctionDone = _cachedCorrectionDone;
        self.source = self.usePoints ? @"corrected" : @"screenshot";
        if(!self.usePoints)
        {
            self.nodes = [PGSnapshotTree pixelNodes:self.nodes avoidingDisabledInSnapshotNodes:snapshot.nodes pixelSize:self.pixelSize screenSize:self.screenSize];
            self.pixelNodes = self.nodes;
        }
        return;
    }
    self.source = @"screenshot";
    self.nodes = [self pixelNodesClearOfExcluded:[PGScreenGrab nodesFromGray:gray.bytes width:pixelWidth height:pixelHeight segmentation:segmentation] application:application];
    self.nodes = [PGSnapshotTree pixelNodes:self.nodes avoidingDisabledInSnapshotNodes:snapshot.nodes pixelSize:self.pixelSize screenSize:self.screenSize];
    self.pixelNodes = self.nodes;
    [self applyScreenOCRIfNeededWithGray:gray pixelSize:CGSizeMake(pixelWidth, pixelHeight) fingerprint:fingerprint];
    [self applyVisualIconDetectorIfNeededWithPixelSize:CGSizeMake(pixelWidth, pixelHeight) fingerprint:fingerprint];
    if(correctClicks && fingerprint != 0 && self.hierarchyInspected)
    {
        _cachedFingerprint = fingerprint;
        _cachedNodes = self.nodes;
        _traceCacheObservationID = self.observationID;
        _cachedActivity = nil;
        _cachedOutside = NO;
        _cachedPointTree = NO;
        _cachedCorrectionDone = NO;
    }
}

// The accessibility tree was read successfully but exposes no interactive nodes (games, Unity/Cocos/Metal
// canvases, fully custom-drawn UIs). That is not a covering screen: fall back to what is visible by pixels
// (segmentation holes + OCR + visual icon detector) so exploration and the blind grid can still work.
// Returns NO and leaves the "unread" verdict untouched when the pixels yield nothing to operate on.
- (BOOL)adoptPixelFallbackForEmptyHierarchyWithSegmentation:(PGSegmentation *)segmentation
{
    _emptyHierarchyStreak += 1;
    NSUInteger requiredStreak = _pixelFallbackSeen ? PGPixelFallbackReentryEmptyStreak : PGPixelFallbackEmptyStreak;
    if(_emptyHierarchyStreak < requiredStreak) return NO;
    UIImage *img = [self ensureScreenshot];
    if(img == nil) return NO;
    NSInteger pw = 0, ph = 0;
    NSData *gray = [PGScreenGrab grayDataFromImage:img width:&pw height:&ph];
    if(gray == nil || pw < 2 || ph < 2) return NO;
    NSString *previousSource = self.source;
    uint64_t previousFingerprint = self.fingerprint;
    CGSize previousPixelSize = self.pixelSize;
    uint64_t fingerprint = [PGScreenGrab hashGray:gray.bytes width:pw height:ph];
    if(fingerprint != 0 && self.visualFingerprint != nil && self.visualFingerprint.enabled)
    {
        CGImageRef cgImg = NULL;
#if TARGET_OS_IPHONE
        cgImg = img.CGImage;
#endif
        BOOL matched = NO;
        float dist = -1.0f;
        double fpMs = 0.0;
        fingerprint = [self.visualFingerprint canonicalFingerprintForImage:cgImg
                                                            rawFingerprint:fingerprint
                                                           matchedExisting:&matched
                                                                  distance:&dist
                                                            durationMillis:&fpMs];
        if(matched)
        {
            [self.eventLog recordEventType:@"visual_fingerprint_cluster" fields:@{
                @"observation_id": self.observationID ?: @"",
                @"canonical": @(fingerprint),
                @"distance": @(dist),
                @"duration_ms": @(fpMs)
            }];
        }
    }
    _stepGray = gray;
    self.pixelSize = CGSizeMake(pw, ph);
    [self syncScreenSizeOrientationWithPixelSize:self.pixelSize];
    if(fingerprint != 0) self.fingerprint = fingerprint;
    self.source = @"screenshot";
    self.usePoints = NO;
    NSArray<PGElementNode *> *holes = segmentation != nil
        ? [PGScreenGrab nodesFromGray:gray.bytes width:pw height:ph segmentation:segmentation] : @[];
    NSInteger statusBarLimitPx = (NSInteger)llround((double)ph * (pw > ph ? 0.04 : 0.065));
    NSInteger homeIndicatorTopPx = (NSInteger)llround((double)ph * 0.965);
    double scaleX = self.screenSize.width > 1 ? (double)pw / self.screenSize.width : 1.0;
    double scaleY = self.screenSize.height > 1 ? (double)ph / self.screenSize.height : 1.0;
    NSInteger minDimPx = (NSInteger)llround(12.0 * fmin(scaleX, scaleY));
    NSMutableArray<PGElementNode *> *kept = [NSMutableArray arrayWithCapacity:holes.count];
    for(PGElementNode *h in holes)
    {
        if(h.rect.top + h.rect.height <= statusBarLimitPx) continue;
        // Exclude iOS bottom Home Indicator band and tiny sub-12pt noise specks (e.g. 11x8 at y=924).
        if(h.rect.top >= homeIndicatorTopPx) continue;
        if(h.rect.width < minDimPx && h.rect.height < minDimPx) continue;
        [kept addObject:h];
    }
    self.nodes = kept;
    self.pixelNodes = kept;
    [self applyScreenOCRIfNeededWithGray:gray pixelSize:self.pixelSize fingerprint:self.fingerprint];
    [self applyVisualIconDetectorIfNeededWithPixelSize:self.pixelSize fingerprint:self.fingerprint];
    if(self.nodes.count == 0)
    {
        self.source = previousSource;
        self.fingerprint = previousFingerprint;
        self.pixelSize = previousPixelSize;
        return NO;
    }
    self.pixelNodes = self.nodes;
    self.hierarchyInspected = !self.axSkipped;
    self.hierarchyUnread = NO;
    self.outside = NO;
    self.pixelFallback = YES;
    _pixelFallbackSeen = YES;
    [self.eventLog recordEventType:@"observation_pixel_fallback" fields:@{
        @"observation_id": self.observationID ?: @"",
        @"reason": @"empty_hierarchy",
        @"nodes": @(self.nodes.count)}];
    return YES;
}

- (void)advanceOCRStagnationForFingerprint:(uint64_t)fingerprint
{
    if(fingerprint != 0 && fingerprint == _ocrStagnationFingerprint) _ocrStagnationCount += 1;
    else { _ocrStagnationFingerprint = fingerprint; _ocrStagnationCount = 0; }
    // Keep stagnationRetry active on every subsequent stagnant capture once threshold is reached:
    // PGScreenOCR hits its 0ms fingerprint cache, and PGTargetReadiness needs >= 2 consecutive
    // observations of an OCR button to confirm and click it (pulsing 1-in-6 caused the nodes to vanish
    // on the confirmation step and cancel every OCR click).
    _ocrStagnationDue = _ocrStagnationCount >= 6;
}

- (void)applyScreenOCRIfNeededWithGray:(NSData *)gray pixelSize:(CGSize)pixelSize fingerprint:(uint64_t)fingerprint
{
    if(self.screenOCR == nil || self.outside) return;
    CGImageRef cgImage = NULL;
#if TARGET_OS_IPHONE
    cgImage = self.image.CGImage;
#endif
    if(cgImage == NULL && self.screenOCR.recognizer == nil) return;
    BOOL convertFromPixels = (!self.usePoints && pixelSize.width >= 2 && pixelSize.height >= 2 && self.screenSize.width >= 2 && self.screenSize.height >= 2);
    NSArray<PGElementNode *> *inputNodes = convertFromPixels
        ? PGScaleNodeList(self.nodes, pixelSize, self.screenSize)
        : self.nodes;
    // The same fingerprint for several consecutive captures means the actions are not changing the screen. Native
    // controls may then be hiding the real CTA (e.g. a custom-drawn "Skip"): force one OCR read every 6th repeat.
    if(!_ocrStagnationAdvanced) [self advanceOCRStagnationForFingerprint:fingerprint];
    _ocrStagnationAdvanced = NO;
    self.screenOCR.stagnationRetry = _ocrStagnationDue;
    PGScreenOCRResult *result = [self.screenOCR augmentNodes:inputNodes
                                                      source:self.source
                                                       image:cgImage
                                                        gray:gray
                                                   pixelSize:pixelSize
                                                  screenSize:self.screenSize
                                                 fingerprint:fingerprint];
    self.screenOCR.stagnationRetry = NO;
    if(!result.triggered) return;
    _lastOCRAugmented = YES;
    _lastOCRAddedNodes = result.addedNodes;
    if(result.mergedLabels > 0 || result.addedNodes > 0)
    {
        BOOL hadExplorationNodes = (_explorationNodes != nil);
        NSArray<PGElementNode *> *filteredPointNodes = [self pointNodesClearOfExcluded:result.nodes];
        if(convertFromPixels)
        {
            self.nodes = PGScaleNodeList(filteredPointNodes, self.screenSize, pixelSize);
            self.pixelNodes = self.nodes;
        }
        else
        {
            self.nodes = filteredPointNodes;
            if(self.usePoints && hadExplorationNodes)
            {
                NSArray<PGElementNode *> *operable = [self operableSnapshotNodes:self.nodes];
                if(operable.count > 0) _explorationNodes = [operable copy];
            }
        }
    }
    [self.eventLog recordEventType:@"observation_ocr" fields:@{
        @"observation_id": self.observationID ?: @"",
        @"source": self.source ?: @"unknown",
        @"trigger_reason": result.triggerReason ?: @"",
        @"duration_ms": @((NSInteger)llround(result.durationMillis)),
        @"recognized_count": @(result.recognizedCount),
        @"merged_labels": @(result.mergedLabels),
        @"added_nodes": @(result.addedNodes),
        @"cache_hit": @(result.cacheHit),
        @"fingerprint": @(fingerprint),
        @"categories": result.categoryCounts ?: @{},
        @"error_texts": result.errorTexts ?: @[]
    }];
    if(result.errorTexts.count > 0)
    {
        [self.eventLog recordEventType:@"ocr_error_surface" fields:@{
            @"observation_id": self.observationID ?: @"",
            @"activity": self.activity ?: @"",
            @"source": self.source ?: @"unknown",
            @"error_texts": result.errorTexts
        }];
    }
}

- (void)syncScreenSizeOrientationWithPixelSize:(CGSize)pixelSize
{
    if(pixelSize.width >= 2 && pixelSize.height >= 2 && self.screenSize.width >= 2 && self.screenSize.height >= 2)
    {
        BOOL pxLandscape = pixelSize.width > pixelSize.height;
        BOOL ptLandscape = self.screenSize.width > self.screenSize.height;
        if(pxLandscape != ptLandscape)
        {
            self.screenSize = CGSizeMake(self.screenSize.height, self.screenSize.width);
            _cachedScreenSize = self.screenSize;
        }
    }
}

- (void)applyVisualIconDetectorIfNeededWithPixelSize:(CGSize)pixelSize fingerprint:(uint64_t)fingerprint
{
    _lastVisualDetectorAugmented = NO;
    _lastVisualDetectorAddedNodes = 0;
    if(self.visualDetector == nil || self.outside) return;
    if(!self.visualDetector.enabled || ![self.visualDetector isModelAvailable]) return;
    [self syncScreenSizeOrientationWithPixelSize:pixelSize];
    BOOL convertFromPixels = (!self.usePoints && pixelSize.width >= 2 && pixelSize.height >= 2 && self.screenSize.width >= 2 && self.screenSize.height >= 2);
    NSArray<PGElementNode *> *inputNodes = convertFromPixels
        ? PGScaleNodeList(self.nodes, pixelSize, self.screenSize)
        : self.nodes;
    if(![PGVisualIconDetector shouldTriggerForSource:self.source nodes:inputNodes ocrAddedNodes:_lastOCRAddedNodes screenSize:self.screenSize triggerReason:NULL])
    {
        [self.visualDetector noteStepUnused];
        return;
    }
    CGImageRef cgImage = NULL;
#if TARGET_OS_IPHONE
    if(self.image == nil) (void)[self ensureScreenshot];
    cgImage = self.image.CGImage;
#endif
    if(cgImage == NULL && self.visualDetector.detector == nil) return;
    PGVisualIconResult *result = [self.visualDetector augmentNodes:inputNodes
                                                            source:self.source
                                                             image:cgImage
                                                        screenSize:self.screenSize
                                                       fingerprint:fingerprint
                                                     ocrAddedNodes:_lastOCRAddedNodes];
    if(!result.triggered) return;
    _lastVisualDetectorAugmented = YES;
    _lastVisualDetectorAddedNodes = result.addedNodes;
    if(result.addedNodes > 0)
    {
        BOOL hadExplorationNodes = (_explorationNodes != nil);
        NSArray<PGElementNode *> *filteredPointNodes = [self pointNodesClearOfExcluded:result.nodes];
        if(convertFromPixels)
        {
            self.nodes = PGScaleNodeList(filteredPointNodes, self.screenSize, pixelSize);
            self.pixelNodes = self.nodes;
        }
        else
        {
            self.nodes = filteredPointNodes;
            if(self.usePoints && hadExplorationNodes)
            {
                NSArray<PGElementNode *> *operable = [self operableSnapshotNodes:self.nodes];
                if(operable.count > 0) _explorationNodes = [operable copy];
            }
        }
    }
    [self.eventLog recordEventType:@"observation_visual_detector" fields:@{
        @"observation_id": self.observationID ?: @"",
        @"source": self.source ?: @"unknown",
        @"orientation": (self.screenSize.width > self.screenSize.height ? @"landscape" : @"portrait"),
        @"trigger_reason": result.triggerReason ?: @"",
        @"duration_ms": @((NSInteger)llround(result.durationMillis)),
        @"detected_count": @(result.detectedCount),
        @"added_nodes": @(result.addedNodes),
        @"cache_hit": @(result.cacheHit),
        @"model_available": @(result.modelAvailable),
        @"fingerprint": @(fingerprint),
        @"classes": result.classCounts ?: @{}
    }];
}

@end
