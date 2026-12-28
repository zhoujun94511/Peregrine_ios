#import <Foundation/Foundation.h>
#import "PGAnomalyTrail.h"

NS_ASSUME_NONNULL_BEGIN
@class PGRecoveryLedger, PGObservationTrace;

// Appends one JSON object per line for a single run.
// A failed write is logged once and does not stop exploration.
@interface PGEventLog : NSObject
@property (nonatomic, copy, readonly) NSString *taskID;
@property (nonatomic, copy, readonly) NSString *filePath;
// Page of the current step, written into every event while set.
@property (atomic, copy, nullable) NSString *activity;
@property (nonatomic, strong, readonly) PGAnomalyTrail *anomalies;
@property (nonatomic, strong, readonly) PGRecoveryLedger *recovery;
@property (atomic, strong, readonly, nullable) PGObservationTrace *observationTrace;

- (instancetype)initWithDirectory:(NSString *)directory;
- (void)recordEventType:(NSString *)type fields:(nullable NSDictionary *)fields;
// Explicit local diagnostics only; normal runs never store semantic node text.
- (void)enableObservationTrace;
- (NSTimeInterval)currentUptime;
- (NSTimeInterval)traceUptimeForSite:(NSString *)site;
- (void)traceKind:(NSString *)kind payload:(NSDictionary *)payload;
- (NSString *)anomaliesLine;
- (NSDictionary *)anomaliesFields;
// Waits until currently queued lines have been written without closing the log.
- (void)flush;
// Waits until queued lines have been written and closes the log permanently.
- (void)finish;
@end

NS_ASSUME_NONNULL_END
