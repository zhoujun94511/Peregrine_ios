#import "PGElementTree.h"

NS_ASSUME_NONNULL_BEGIN
// Finite request budget for one continuous protected visit. This component
// receives an already validated exit; it never classifies or authorizes UI.
@interface PGPaywallExit : NSObject
@property (nonatomic, readonly) BOOL active;
@property (nonatomic, copy, readonly) NSDictionary *fields;
@property (nonatomic, strong, readonly, nullable) PGElementNode *requestedExit;
@property (nonatomic, copy, readonly, nullable) NSString *endReason;
// After the final issued request, observe its effect without granting inputs.
// Two fresh paywall captures after a short settling interval prove persistence;
// twelve inconclusive samples end as unverified, never as a successful exit.
- (void)observeSettlementScene:(nullable NSString *)scene observationID:(nullable NSString *)identifier
                     captured:(NSTimeInterval)captured readable:(BOOL)readable;
// A different protected gate cannot start another restart after this visit's
// final request. End unverified instead; that scene is never ordinary input.
- (void)stopBeforeCompetingRestart;
- (NSString *)actionForExit:(nullable PGElementNode *)exit observationID:(nullable NSString *)identifier
                  captured:(NSTimeInterval)captured readable:(BOOL)readable allowsRestart:(BOOL)allowsRestart;
// The gate supplies a validated semantic Back role. An untried fresh control
// can execute an existing Back request; this does not grant another request.
- (NSString *)actionForExit:(nullable PGElementNode *)exit navigationExit:(nullable PGElementNode *)navigationExit
             observationID:(nullable NSString *)identifier captured:(NSTimeInterval)captured
                  readable:(BOOL)readable allowsRestart:(BOOL)allowsRestart;
// Pure identity query for candidate selection; never spends or renews budget.
- (BOOL)hasAttemptedExit:(PGElementNode *)exit;
- (void)noteCommandReturnedAt:(NSTimeInterval)returnedAt;
// Cancels correlation, not expenditure. Unknown/high priority interruptions
// cannot replenish close identities or back/restart requests.
- (void)suspend;
// Two distinct, increasing ordinary observations end a visit. Legacy metadata
// may keep the old protected ladder, but cannot confirm departure or a bonus.
- (BOOL)observeAbsence:(nullable NSString *)identifier captured:(NSTimeInterval)captured readable:(BOOL)readable;
- (void)reset;
// A restart that found no exit control is remembered across the relaunch reset.
// The next no-exit paywall must stop instead of starting another ladder.
- (void)noteRestartIssuedWithoutExit;
- (BOOL)returnedWithoutExitAfterRestart;
- (void)clearReturnedWithoutExit;
- (void)exhaustReturnedVisit;
@end
NS_ASSUME_NONNULL_END
