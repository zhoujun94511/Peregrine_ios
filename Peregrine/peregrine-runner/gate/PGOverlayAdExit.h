#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import "PGElementTree.h"
#import "PGOverlayGate.h"

NS_ASSUME_NONNULL_BEGIN

@class PGEventLog, PGStepScreen;

// Encapsulates the full-screen ad exit state machine (semantic left/right close,
// visual close probe, loading/effect windows, confirm-exit dialog, BACK, and restart).
@interface PGOverlayAdExit : NSObject

@property (nonatomic, weak, nullable) PGEventLog *eventLog;
// Optional hooks allowing PGOverlayGate (or test subclasses) to supply custom clock/visual close probes.
@property (nonatomic, copy, nullable) NSTimeInterval (^uptimeProvider)(void);
@property (nonatomic, copy, nullable) PGElementNode * _Nullable (^visualCloseProvider)(PGStepScreen *screen);
@property (nonatomic, copy, nullable) BOOL (^visualCloseDecider)(PGOverlayDecision *decision, PGStepScreen *screen, NSArray<PGElementNode *> *nodes);

+ (nullable PGElementNode *)defaultVisualAdCloseForScreen:(PGStepScreen *)screen;

- (BOOL)decideVisualAdClose:(PGOverlayDecision *)decision screen:(PGStepScreen *)screen nodes:(NSArray<PGElementNode *> *)nodes;

- (BOOL)isPendingDecision:(nullable PGOverlayDecision *)decision;
- (void)noteDecision:(PGOverlayDecision *)decision succeeded:(BOOL)succeeded;
- (void)decideAd:(PGOverlayDecision *)decision
           nodes:(NSArray<PGElementNode *> *)nodes
           space:(CGSize)space
          points:(BOOL)points
          screen:(PGStepScreen *)screen;
- (void)reset;

@end

NS_ASSUME_NONNULL_END
