#import <Foundation/Foundation.h>
#import "PGStubClient.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, PGStubTreeVerdict) {
    PGStubTreeKeep,
    // The stub answered a probe after an empty tree; fetch the tree again.
    PGStubTreeRetry,
    // The stub is given up for the rest of the run.
    PGStubTreeLost,
};

// Whether the stub's view tree is the screen source for this run.
// The launch probe decides first. The first empty tree of a streak triggers a
// 4-second probe, which covers the stub's 2-second start after an app restart.
// After 5 empty trees in a row another probe runs; if it fails, the stub is lost.
// At launch the stub must report the app under test through app_info; a stub that
// reports another bundle or cannot provide app_info is not used.
@interface PGStubWatch : NSObject
@property (nonatomic, readonly) BOOL alive;
@property (nonatomic, copy, readonly, nullable) NSString *targetVersion;
// Cooldown between background reconnect probes after PGStubTreeLost (defaults to 30s).
@property (nonatomic, assign) NSTimeInterval reconnectCooldownSeconds;
// Selection/ownership facts only; capability declarations are not proof of a
// particular installed binary or permission to act on any node.
- (NSDictionary *)diagnostics;
- (instancetype)initWithClient:(PGStubClient *)client port:(NSInteger)port bundleID:(NSString *)bundleID;
- (BOOL)probeAtLaunch;
// Short warmup probe after the runner restarts the target app so the first frame
// does not burn empty-tree tolerance while the stub binds its loopback socket.
- (BOOL)reprobeAfterRestart;
// Bounded backoff reconnection after PGStubTreeLost; never probes outside a verified run.
- (BOOL)attemptReconnectIfEligible;
- (PGStubTreeVerdict)noteTree:(nullable NSArray *)tree;
// Temporary busy responses (-32000/-32001) do not count toward empty-tree loss.
- (PGStubTreeVerdict)noteTree:(nullable NSArray *)tree busy:(BOOL)busy;
@end

NS_ASSUME_NONNULL_END
