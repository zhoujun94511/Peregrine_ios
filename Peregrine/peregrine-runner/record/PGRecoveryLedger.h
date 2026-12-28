#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
// Run-local, bounded bookkeeping. It never grants permission or selects actions.
// The caller supplies monotonic time; lifecycle return alone is never success.
@interface PGRecoveryLedger : NSObject
@property (nonatomic, readonly) BOOL active;
@property (nonatomic, readonly) BOOL awaitingObservation;
// Immutable run-local diagnostics. They grant no execution permission and do
// not alter serialized events. Consumers must bind a result to its exact ID.
@property (nonatomic, copy, readonly, nullable) NSDictionary *currentEpisode;
@property (nonatomic, copy, readonly, nullable) NSDictionary *lastFinishedEpisode;
// ID of the most recent recovery observation only if it passed freshness,
// foreground and ordinary-scene checks. Nil on rejection. Result attribution
// may consume it once; it never authorizes an input or completes a recovery.
@property (nonatomic, copy, readonly, nullable) NSString *planningObservationID;
- (NSArray<NSDictionary *> *)consumeEvent:(NSDictionary *)event uptime:(NSTimeInterval)uptime;
@end
NS_ASSUME_NONNULL_END
