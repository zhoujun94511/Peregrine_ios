#import <XCTest/XCTest.h>
#import "PGBehavior.h"
#import "PGSegmentation.h"
#import "PGStubClient.h"
#import "PGElementExclusion.h"
@class PGEventLog;
@class PGTreeIntegrity;
@class PGSnapshotStructure;
@class PGScreenOCR;
@class PGVisualIconDetector;
@class PGVisualFingerprint;

NS_ASSUME_NONNULL_BEGIN

@interface PGStepSnapshot : NSObject
@property (nonatomic, copy) NSArray<PGElementNode *> *nodes;
@property (nonatomic, copy, nullable) NSString *pageName;
@property (nonatomic, assign) BOOL outside;
// YES when the pure-canvas AX backoff returned a synthetic empty snapshot without reading the AX tree.
// Such a snapshot is NOT evidence of an inspected hierarchy.
@property (nonatomic, assign) BOOL axSkipped;
// Exception reason when the snapshot threw; nodes is then empty.
@property (nonatomic, copy, nullable) NSString *failure;
@property (nonatomic, assign) NSInteger elapsedMillis;
// nil means structural evidence was not acquired (including legacy recordings).
// Public snapshot title/geometry do not establish content ownership.
@property (nonatomic, strong, nullable) NSNumber *navigationOnly;
@property (nonatomic, assign) BOOL bodyAvailable;
@property (nonatomic, copy, nullable) NSString *sourceObservationID;
// Same-read qualification join only, after exclusion/pruning/final paths.
// nil means ancestry was not acquired; an empty array means no eligible text.
@property (nonatomic, copy, nullable) NSArray<NSString *> *bodyTextPaths;
// Independent pre-prune public structure. nil means unreported capability;
// unavailable/truncated is explicit, never "there was no covering container".
@property (nonatomic, strong, nullable) PGSnapshotStructure *structure;
@property (nonatomic, assign) BOOL keyboardVisible;
@property (nonatomic, assign) CGFloat keyboardTopY;
@property (nonatomic, assign) BOOL keyboardHasSubmit;
@end

// The nodes for one step, including the fingerprint cache.
// Pixel regions are reused at most 3 steps for the same fingerprint after a
// readable, uncovered hierarchy. Semantic point trees always use this step's read.
@interface PGStepScreen : NSObject
{
@package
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
    NSArray<NSDictionary<NSString *, id> *> *_cachedVisualEvidence;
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
// Independent parsing integrity. nil is unreported legacy capability.
@property (nonatomic, strong, nullable) PGTreeIntegrity *treeIntegrity;
// This capture's public structure only. Stub/pixel caches cannot refresh it.
@property (nonatomic, strong, nullable) PGSnapshotStructure *snapshotStructure;
// Capture generation and monotonic start: cached content does not become a fresh read.
@property (nonatomic, copy, nullable) NSString *observationID;
@property (nonatomic, assign) NSTimeInterval captureStartedAt;
@property (nonatomic, copy) NSString *source;
// application.frame.size read once per capture; each read is a round trip to the app.
@property (nonatomic, assign) CGSize screenSize;
@property (nonatomic, copy) NSArray<PGElementNode *> *nodes;
@property (nonatomic, copy, nullable) NSArray<PGElementNode *> *pixelNodes;
// Candidate geometry filtering must not discard evidence used by scene gates,
// readiness or final whole-snapshot revalidation. Other sources return nodes.
@property (nonatomic, copy, readonly) NSArray<PGElementNode *> *explorationNodes;
@property (nonatomic, copy, nullable) NSString *activity;
@property (nonatomic, copy, nullable) NSArray *rawTree;
@property (nonatomic, assign) CGSize pixelSize;
// Kept for this step only; nil when the stub tree was used.
@property (nonatomic, strong, nullable) UIImage *image;
@property (nonatomic, strong, readonly, nullable) NSData *stepGray;
@property (nonatomic, assign) uint64_t fingerprint;
@property (nonatomic, assign) BOOL outside;
// YES only after this step read a hierarchy. A cache of a screen that was not covered stays NO, so it cannot clear a cover timer.
@property (nonatomic, assign) BOOL hierarchyInspected;
// YES when this step's hierarchy was NOT actually read (pure-canvas AX backoff). Never counts as inspected.
@property (nonatomic, assign) BOOL axSkipped;
// Set by the runner while a protected scene (paywall / image preview) needs verified AX reads: disables the backoff.
@property (nonatomic, assign) BOOL forceFullAXProbe;
// YES when this step's snapshot threw or returned nil. That step is not explored.
@property (nonatomic, assign) BOOL hierarchyUnread;
// YES when the accessibility tree was read successfully but empty (game / canvas) and this step's nodes come
// from pixels (segmentation + OCR + visual detector) instead. Gates that re-read the AX tree must not treat
// the empty re-read as "unreadable" for such a step.
@property (nonatomic, assign) BOOL pixelFallback;
// YES when the stub reported temporary busy (-32000/-32001) on this capture.
@property (nonatomic, assign) BOOL stubBusy;
@property (nonatomic, assign) BOOL usePoints;
@property (nonatomic, assign) BOOL correctionDone;
// Applied to every node source before the nodes are cached.
@property (nonatomic, strong, nullable) PGElementExclusion *exclusion;
@property (nonatomic, strong, nullable) PGEventLog *eventLog;
// Optional on-demand Apple Vision OCR fallback for low-accessibility screens.
@property (nonatomic, strong, nullable) PGScreenOCR *screenOCR;
@property (nonatomic, assign, readonly) BOOL lastOCRAugmented;
@property (nonatomic, assign, readonly) NSUInteger lastOCRAddedNodes;
// Optional on-demand CoreML icon detector and Vision semantic fingerprint for
// games, custom-rendered canvases, and sparse-AX screens.
@property (nonatomic, strong, nullable) PGVisualIconDetector *visualDetector;
@property (nonatomic, strong, nullable) PGVisualFingerprint *visualFingerprint;
@property (nonatomic, assign, readonly) BOOL lastVisualDetectorAugmented;
@property (nonatomic, assign, readonly) NSUInteger lastVisualDetectorAddedNodes;
// Normalized top-left visual detections (including blocked safety classes like ad_badge / purchase_cta)
// preserved for read-only overlay classification.
@property (nonatomic, copy) NSArray<NSDictionary<NSString *, id> *> *visualEvidence;
// YES when a transition changed the foreground page between before/after reads.
@property (nonatomic, assign, readonly) BOOL unstableSnapshot;
// Optional bounded XCTest quiescence wait around snapshot acquisition.
@property (nonatomic, assign) NSTimeInterval snapshotIdleWaitLimit;
- (void)captureInApplication:(XCUIApplication *)application
                    stubAlive:(BOOL)stubAlive
                       client:(PGStubClient *)client
                         port:(NSInteger)port
                 snapshotMode:(BOOL)snapshotMode
                correctClicks:(BOOL)correctClicks
                 segmentation:(PGSegmentation *)segmentation;
- (nullable UIImage *)ensureScreenshot;
- (void)rememberOutsidePage:(nullable NSString *)pageName fingerprint:(uint64_t)fingerprint;
- (void)rememberCorrectedNodes:(NSArray<PGElementNode *> *)nodes activity:(nullable NSString *)activity fingerprint:(uint64_t)fingerprint;
- (void)rememberCorrectionAttempted;
// Drops the fingerprint cache so the next capture reads the hierarchy again.
- (void)discardTreeCache;
// The XCUI snapshot of this step. Taken on first use and shared until the next capture.
- (PGStepSnapshot *)snapshotInApplication:(XCUIApplication *)application;
// Already acquired in this capture, including isolated covering nodes. Never reads UI.
@property (nonatomic, strong, readonly, nullable) PGStepSnapshot *capturedSnapshot;
@property (nonatomic, assign, readonly) BOOL keyboardVisible;
@property (nonatomic, assign, readonly) CGFloat keyboardTopY;
@property (nonatomic, assign, readonly) BOOL keyboardHasSubmit;
@end

NS_ASSUME_NONNULL_END
