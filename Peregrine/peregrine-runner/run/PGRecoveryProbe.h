#import <XCTest/XCTest.h>
@class PGStepScreen, PGOverlayDecision, PGEventLog;
NS_ASSUME_NONNULL_BEGIN
// Converts only existing observations into diagnostic evidence. No scene rules.
@interface PGRecoveryProbe : NSObject
- (instancetype)initWithLog:(PGEventLog *)log;
- (void)tick;
- (void)observeScreen:(PGStepScreen *)screen decision:(nullable PGOverlayDecision *)decision foreground:(BOOL)foreground;
- (void)observeUnavailable:(NSString *)scene foreground:(BOOL)foreground;
- (void)interrupt:(NSString *)reason;
- (BOOL)shouldWaitForVerification;
- (void)finish;
@end
NS_ASSUME_NONNULL_END
